import Foundation

/// The rule "check the speaker before anyone else sees the segment".
///
/// In owner-only mode a segment reaches the recogniser and the sender only
/// after the verifier said "owner" for this very generation. Not enrolled,
/// too short, someone else, a verifier that fails, or an answer that comes
/// back after the call moved on: all are stopped here. An ordinary call
/// passes through untouched and is never verified.
///
/// `OwnerFilter` owns the one gate the app uses, with the local verifier
/// behind it. It is a filter for whose words get transcribed. It is not a
/// proof of who is speaking and unlocks nothing.
struct VoiceFrames: Sendable {
    let rate: Int
    let samples: [Float]
    var seconds: Double { rate > 0 ? Double(samples.count) / Double(rate) : 0 }
    var usable: Bool { (8000...96000).contains(rate) && samples.allSatisfy { $0.isFinite } }
}

enum OwnerVerdict: Sendable {
    case owner, other, notEnrolled
}

@MainActor final class OwnerGate {
    enum Mode { case everyone, ownerOnly }
    enum Refusal: Equatable { case notEnrolled, tooShort, stranger, unavailable, stale }
    enum Outcome: Equatable { case passed, refused(Refusal) }
    typealias Verifier = @MainActor (VoiceFrames) async throws -> OwnerVerdict

    /// Shorter than this there is not enough voice to tell anyone apart.
    static let shortest = 1.0

    let mode: Mode
    /// Set once by whoever owns the gate. Without one, nothing passes.
    var verifier: Verifier?
    private(set) var generation = 0

    init(mode: Mode, verifier: Verifier?) {
        self.mode = mode
        self.verifier = verifier
    }

    /// Mute, hang-up, lock or a new call: every answer still on its way is old.
    func renew() { generation &+= 1 }

    func admit(_ frames: VoiceFrames) async -> Outcome {
        guard mode == .ownerOnly else { return .passed }
        guard frames.usable, frames.seconds >= Self.shortest else { return .refused(.tooShort) }
        guard let verifier else { return .refused(.unavailable) }
        let issued = generation
        let verdict: OwnerVerdict
        do {
            verdict = try await verifier(frames)
        } catch {
            return .refused(issued == generation ? .unavailable : .stale)
        }
        guard issued == generation else { return .refused(.stale) }
        switch verdict {
        case .owner: return .passed
        case .other: return .refused(.stranger)
        case .notEnrolled: return .refused(.notEnrolled)
        }
    }

    /// The only way a segment gets to the recogniser and on to the sender.
    @discardableResult
    func relay(_ frames: VoiceFrames, recognise: @MainActor (VoiceFrames) async -> String?,
               send: @MainActor (String) -> Void) async -> Outcome {
        let outcome = await admit(frames)
        guard outcome == .passed else { return outcome }
        let issued = generation
        guard let words = await recognise(frames) else { return .refused(.unavailable) }
        guard issued == generation else { return .refused(.stale) }
        send(words)
        return .passed
    }
}
