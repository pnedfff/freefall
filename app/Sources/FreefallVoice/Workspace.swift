import Foundation
import FreefallCore
import FreefallClient

/// Shared by the command, background AX operations and their final commit.
final class TurnPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    func invalidate() { lock.withLock { valid = false } }
    var current: Bool { lock.withLock { valid } }
    func check() throws { if !current || Task.isCancelled { throw CancellationError() } }
}

struct VoiceReview: Identifiable {
    let id = UUID()
    let step: VoiceStep
    let app: TogetherApp?
    let location: TogetherLocation?
    let element: TogetherTarget?
    let text: String
    let title: String
}

enum WorkspaceResult {
    case done(String)
    case material(String)
    case review(VoiceReview)
}

@MainActor
protocol VoiceWorkspace: AnyObject {
    var current: TogetherApp? { get }
    var spokenNames: [String] { get }
    func execute(_ step: VoiceStep, material: String, target: TogetherApp?, ticket: TurnPermit) async throws -> WorkspaceResult
    func apply(_ review: VoiceReview, ticket: TurnPermit) async throws -> String
    func restore(_ review: VoiceReview, ticket: TurnPermit) async throws
    func reset()
}

extension VoiceStep {
    var needsAccess: Bool {
        switch op {
        case .find, .click, .up, .down, .tab, .copy, .sel, .page, .put, .dir: return true
        default: return false
        }
    }
}
