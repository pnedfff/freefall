import AVFoundation
import Foundation

enum SpeechChoice: String, CaseIterable, Sendable {
    case nano = "Fun-ASR-Nano"
    case qwen = "Qwen3-ASR 1.7B"
    case system = "系统听写"
    var directory: String? {
        switch self {
        case .nano: return "Fun-ASR-Nano-2512"
        case .qwen: return "Qwen3-ASR-1.7B-8bit"
        case .system: return nil
        }
    }
}

struct VoiceClip: Encodable, Sendable {
    let rate: Int
    var samples: Data
    var terms: [String] = []
}

/// Copies only the first channel of the buffers actually yielded to Apple's
/// analyser, keeping its exact time base. No microphone, URL or disk access.
final class UtteranceBuffer: @unchecked Sendable {
    private struct Block {
        let start: Int
        let floats: [Float]
        var end: Int { start + floats.count }
    }
    private let lock = NSLock()
    private var rate = 0, frames = 0, consumed = 0
    private var chunks = [Block]()
    private var invalid = false

    func append(_ audio: AVAudioPCMBuffer) {
        let hz = Int(audio.format.sampleRate.rounded())
        let count = Int(audio.frameLength), step = audio.stride
        guard count > 0 else { return }
        let samples: [Float]
        if let f = audio.floatChannelData?.pointee {
            samples = step == 1 ? Array(UnsafeBufferPointer(start: f, count: count)) : (0..<count).map { f[$0 * step] }
        } else if let i = audio.int16ChannelData?.pointee {
            samples = (0..<count).map { Float(i[$0 * step]) / 32768 }
        } else {
            lock.withLock { invalid = true }
            return
        }
        lock.withLock {
            guard (8000...96000).contains(hz), rate == 0 || hz == rate else { invalid = true; return }
            rate = hz
            chunks.append(Block(start: frames, floats: samples))
            frames += count
            if let first = chunks.first, first.end < frames - 28 * rate {
                chunks.removeAll { $0.end < frames - 28 * rate }
            }
        }
    }

    /// Give the decoder a short acoustic lead-in, but never replay any
    /// part of the previous committed utterance. Reject incomplete ranges.
    func take(from start: Double, to end: Double) -> VoiceClip? {
        lock.withLock {
            guard !invalid, rate > 0, start >= 0, end.isFinite, end > start, end - start <= 24.5,
                  end <= Double(frames) / Double(rate) + 0.12, let first = chunks.first else { return nil }
            let from = Int(start * Double(rate)), to = Int(ceil(end * Double(rate)))
            guard from >= first.start - rate / 20, from >= consumed - rate / 16, to > consumed else { return nil }
            let left = max(consumed, first.start, from - rate / 6)
            let right = min(frames, to + rate / 8)
            guard right - left >= Int(0.075 * Double(rate)) else { return nil }
            var data = Data(capacity: (right-left) * MemoryLayout<Float>.size)
            for chunk in chunks where chunk.end > left && chunk.start < right {
                let lo = max(left - chunk.start, 0), hi = min(right - chunk.start, chunk.floats.count)
                chunk.floats.withUnsafeBufferPointer { buffer in
                    data.append(UnsafeBufferPointer(rebasing: buffer[lo..<hi]))
                }
            }
            consumed = to
            chunks.removeAll { $0.end <= consumed }
            guard data.count == (right-left) * MemoryLayout<Float>.size else { return nil }
            return VoiceClip(rate: rate, samples: data)
        }
    }
}

@MainActor protocol FinalSpeech: AnyObject {
    func read(_ audio: VoiceClip, terms: [String]) async throws -> String
    func close()
}

/// One child and two private pipes per microphone session. No socket, URL,
/// shell, inherited environment, on-disk audio or clipboard transport.
@MainActor final class MLXSpeech: FinalSpeech {
    private var worker: SpeechPipe?

    func prepare(_ model: SpeechChoice) async throws {
        close()
        guard let name = model.directory else { return }
        let channel = SpeechPipe(name: name)
        worker = channel
        do { _ = try await channel.ask(nil) }
        catch { if worker === channel { close() }; throw error }
        guard worker === channel else { throw CancellationError() }
    }

    func read(_ audio: VoiceClip, terms: [String]) async throws -> String {
        guard let worker else { throw MindFailure.message("本机语音模型还没准备好。") }
        var clip = audio
        clip.terms = terms
        return try await worker.ask(clip)
    }

    func close() {
        worker?.close()
        worker = nil
    }
}

private final class SpeechPipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "voice.local.final", qos: .userInitiated)
    private let name: String
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private var child: Process?
    private var closed = false
    private var pending: UUID?
    private static let unavailable = MindFailure.message("本机复听未就绪。请检查 Qwen3-ASR 的安装。")
    private static let incomplete = MindFailure.message("没听清整句话，未执行。请再说一次或改用打字。")

    init(name: String) { self.name = name }

    func close() {
        let task = lock.withLock { () -> Process? in
            closed = true
            return child
        }
        if let task, task.isRunning { task.terminate() }
    }

    deinit { close() }

    private func start() throws {
        let fm = FileManager.default
        let base = DialoguePaths.base
        let runtime = base.appendingPathComponent("runtime")
        let binary = runtime.appendingPathComponent("mlx/bin/python")
        let weights = base.appendingPathComponent("models/" + name)
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("VoiceTranscribe.py"),
              fm.isReadableFile(atPath: script.path), fm.isExecutableFile(atPath: binary.path),
              fm.isReadableFile(atPath: weights.appendingPathComponent("model.safetensors").path)
        else { throw Self.unavailable }
        let home = runtime.appendingPathComponent("home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-I","-u","-B",script.path,weights.path]
        process.environment = ["PATH":"/usr/bin:/bin","HOME":home.path,"TMPDIR":home.path,
                               "XDG_CACHE_HOME":home.path,"HF_HOME":home.path,"HF_HUB_OFFLINE":"1",
                               "TRANSFORMERS_OFFLINE":"1","LC_ALL":"en_US.UTF-8"]
        process.currentDirectoryURL = home
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            try process.run()
            child = process
        }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    func ask(_ clip: VoiceClip?) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try exchange(clip)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func exchange(_ clip: VoiceClip?) throws -> String {
        let id = UUID()
        try lock.withLock {
            guard !closed else { throw CancellationError() }
            pending = id
        }
        defer { lock.withLock { pending = nil } }
        DispatchQueue.global().asyncAfter(deadline: .now() + (clip == nil ? 35 : 14)) { [weak self] in
            guard let self else { return }
            let process = self.lock.withLock { () -> Process? in
                guard self.pending == id else { return nil }
                self.closed = true
                return self.child
            }
            if let process, process.isRunning { process.terminate() }
        }
        if let clip {
            guard lock.withLock({ child?.isRunning == true && !closed }) else { throw Self.unavailable }
            var bytes = try JSONEncoder().encode(clip)
            bytes.append(10)
            do { try input.fileHandleForWriting.write(contentsOf: bytes) }
            catch { close(); throw Self.unavailable }
        } else {
            do { try start() } catch { throw Self.unavailable }
        }
        var reply = Data()
        while reply.last != 10 {
            let piece = output.fileHandleForReading.availableData
            guard !piece.isEmpty, reply.count + piece.count < 16384, !lock.withLock({ closed }) else {
                close()
                throw Self.unavailable
            }
            reply.append(piece)
        }
        guard let result = (try? JSONSerialization.jsonObject(with: reply)) as? [String:Any] else {
            close(); throw Self.unavailable
        }
        if clip == nil {
            guard result["ready"] as? Bool == true else { throw Self.unavailable }
            return ""
        }
        guard let text = result["text"] as? String, !text.isEmpty, text.count <= 510 else { throw Self.incomplete }
        return text
    }
}
