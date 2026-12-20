import Foundation
import Darwin

/// The fixed terms of the local speaker check.
enum SpeakerRule {
    static let threshold = "0.62"
    static let rate = 16000
    /// The longest clip the verifier is ever given, in seconds.
    static let longest = 25.0
    /// Voiced time a clip needs: to enrol, and to be checked.
    static let enrolVoiced = 1.5
    static let checkVoiced = 1.0
    static let script = "speaker_gate"
    static let model = "3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced"
    /// Relative to the public app’s Application Support directory.
    static let python = "runtime/speaker/bin/python"
}

enum Enrolment: Equatable, Sendable {
    case collecting(Int)
    case enrolled
    case reject(Int)
}

enum WireFailure: Error, Equatable {
    case missing, closed, timeout, malformed, unsuitable
}

/// The verifier, as the rest of the app sees it. One instance is one child
/// with its own state: a fresh one to enrol, another one restored from the
/// stored record to check a call.
@MainActor protocol SpeakerWire: AnyObject {
    /// Starts the child and waits for its first line.
    func ready() async throws
    func enroll(_ frames: VoiceFrames) async throws -> Enrolment
    /// After three clips: the centroid, validated. Nothing else leaves the child.
    func export() async throws -> Data
    func restore(_ template: Data) async throws -> Bool
    func check(_ frames: VoiceFrames) async throws -> Bool
    func forget() async throws
    /// Tells the child to stop, and makes sure that it does.
    func end()
}

/// The real endpoint: one private child process, spoken to over its own
/// stdin and stdout in JSON lines, stderr discarded. A template travels
/// only through that pipe: never in an argument, the environment, a log, a
/// file or the bridge. Every exchange has a deadline; a child that misses
/// it, or answers out of form, is stopped and the endpoint is closed.
@MainActor final class SpeakerProcess: SpeakerWire {
    struct Launch: Sendable {
        let executable: URL
        let arguments: [String]
        let directory: URL
        let environment: [String: String]

        /// The script ships with the app; the user supplies the interpreter and weights.
        static func standard(bundle: Bundle = .main,
                             home: URL = DialoguePaths.base) -> Launch? {
            let python = home.appendingPathComponent(SpeakerRule.python)
            let model = home.appendingPathComponent("models/" + SpeakerRule.model + ".onnx")
            guard let script = bundle.url(forResource: SpeakerRule.script, withExtension: "py"),
                  FileManager.default.isExecutableFile(atPath: python.path),
                  FileManager.default.isReadableFile(atPath: script.path),
                  FileManager.default.isReadableFile(atPath: model.path) else { return nil }
            return Launch(executable: python,
                          arguments: ["-I", "-B", "-u", script.path, "--model", model.path,
                                      "--threshold", SpeakerRule.threshold, "--private-templates"],
                          directory: python.deletingLastPathComponent(),
                          environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "en_US.UTF-8"])
        }
    }

    private let line: SpeakerLine

    init(_ launch: Launch) { line = SpeakerLine(launch) }

    func ready() async throws {
        guard try await line.ask(nil, seconds: 30)["status"] as? String == "ready" else { throw fail() }
    }

    func enroll(_ frames: VoiceFrames) async throws -> Enrolment {
        let reply = try await line.ask(["op": "enroll", "rate": SpeakerRule.rate, "samples": try Self.pack(frames)], seconds: 20)
        let count = (reply["count"] as? NSNumber)?.intValue ?? -1
        let status = reply["status"] as? String
        if status == "collecting", count == 1 || count == 2 { return .collecting(count) }
        if status == "enrolled", count == 3 { return .enrolled }
        if status == "reject" { return .reject(max(0, count)) }
        throw fail()
    }

    func export() async throws -> Data {
        let reply = try await line.ask(["op": "export"], seconds: 10)
        guard reply["status"] as? String == "template", let text = reply["template"] as? String,
              let template = Data(base64Encoded: text), OwnerRecord.unit(template) else { throw fail() }
        return template
    }

    func restore(_ template: Data) async throws -> Bool {
        guard OwnerRecord.unit(template) else { return false }
        let reply = try await line.ask(["op": "restore", "template": template.base64EncodedString()], seconds: 10)
        switch reply["status"] as? String {
        case "restored": return true
        case "reject": return false
        default: throw fail()
        }
    }

    func check(_ frames: VoiceFrames) async throws -> Bool {
        let reply = try await line.ask(["op": "check", "rate": SpeakerRule.rate, "samples": try Self.pack(frames)], seconds: 12)
        switch reply["status"] as? String {
        case "accept": return true
        case "reject": return false
        default: throw fail()
        }
    }

    func forget() async throws {
        let status = try await line.ask(["op": "forget"], seconds: 10)["status"] as? String
        guard status == nil || status == "empty" else { throw fail() }
    }

    func end() { line.end() }

    /// An answer out of form: the child is not trusted any further.
    private func fail() -> WireFailure {
        line.end()
        return .malformed
    }

    /// Mono Float32 at 16 kHz, finite, within [-1, 1], at most 25 seconds,
    /// as base64 of the little-endian bytes.
    static func pack(_ frames: VoiceFrames) throws -> String {
        guard frames.rate == SpeakerRule.rate, !frames.samples.isEmpty, frames.seconds <= SpeakerRule.longest,
              frames.samples.allSatisfy({ $0.isFinite }) else { throw WireFailure.unsuitable }
        let bounded = frames.samples.map { Float32(bitPattern: min(1, max(-1, $0)).bitPattern.littleEndian) }
        return bounded.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }
}

/// The child and its two pipes. Everything blocking happens on one serial
/// queue of its own: never on the main thread, never on an audio thread.
private final class SpeakerLine: @unchecked Sendable {
    private let launch: SpeakerProcess.Launch
    private let queue = DispatchQueue(label: "voice.owner.wire", qos: .userInitiated)
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private var child: Process?
    private var closed = false
    private var late = false
    private var pending: UUID?

    init(_ launch: SpeakerProcess.Launch) { self.launch = launch }
    deinit { end() }

    func ask(_ request: [String: Any]?, seconds: Double) async throws -> [String: Any] {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try exchange(request, seconds: seconds)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Ask the child to leave, close its input, and stop it if it lingers.
    func end() {
        let process = lock.withLock { () -> Process? in
            guard !closed else { return nil }
            closed = true
            return child
        }
        guard let process else { return }
        // Off the caller's thread: a pipe that is full must not hold up the
        // main thread. The child gets a moment to leave by itself.
        let writer = input.fileHandleForWriting
        DispatchQueue.global().async {
            if process.isRunning { try? writer.write(contentsOf: Data("{\"op\":\"end\"}\n".utf8)) }
            try? writer.close()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            if process.isRunning { process.terminate() }
        }
    }

    private func stop() {
        let process = lock.withLock { () -> Process? in
            closed = true
            return child
        }
        try? input.fileHandleForWriting.close()
        if let process, process.isRunning { process.terminate() }
    }

    private func start() throws {
        let process = Process()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = launch.directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try lock.withLock {
            guard !closed, child == nil else { throw WireFailure.closed }
            do { try process.run() } catch { closed = true; throw WireFailure.missing }
            child = process
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    private func exchange(_ request: [String: Any]?, seconds: Double) throws -> [String: Any] {
        let id = UUID()
        try lock.withLock {
            guard !closed else { throw WireFailure.closed }
            pending = id
        }
        defer { lock.withLock { pending = nil } }
        // The deadline: a child that has not answered by then is stopped,
        // which ends the read below.
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            let overdue = self.lock.withLock { () -> Bool in
                guard self.pending == id else { return false }
                self.late = true
                return true
            }
            if overdue { self.stop() }
        }
        if let request {
            guard lock.withLock({ child?.isRunning == true }) else { stop(); throw WireFailure.closed }
            var bytes = try JSONSerialization.data(withJSONObject: request)
            bytes.append(10)
            do { try input.fileHandleForWriting.write(contentsOf: bytes) }
            catch { stop(); throw WireFailure.closed }
        } else {
            try start()
        }
        // One line, of a bounded size, and nothing after it.
        var reply = Data()
        while reply.last != 10 {
            let piece = output.fileHandleForReading.availableData
            guard !piece.isEmpty, reply.count + piece.count <= 8192, !lock.withLock({ closed }) else {
                let overdue = lock.withLock { late }
                stop()
                throw overdue ? WireFailure.timeout : WireFailure.closed
            }
            reply.append(piece)
        }
        guard reply.firstIndex(of: 10) == reply.index(before: reply.endIndex),
              let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else {
            stop()
            throw WireFailure.malformed
        }
        return object
    }
}
