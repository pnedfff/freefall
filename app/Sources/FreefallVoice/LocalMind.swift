import Foundation

enum MindFailure: LocalizedError, Equatable {
    case missingRuntime, missingModel, boot, timeout, badReply, interrupted
    case message(String)

    var errorDescription: String? {
        switch self {
        case .missingRuntime: return "没找到本机的 llama-server，请检查 Homebrew 的 llama.cpp。"
        case .missingModel: return "未找到 Qwen3.5-4B 模型，请把权重放回 ~/work/freefall/models。"
        case .boot: return "本机模型没能启动，稍后再试。"
        case .timeout: return "模型响应超时，未继续操作。"
        case .badReply: return "这次没能确定你的意思。请换个说法。"
        case .interrupted: return "已停止。"
        case .message(let t): return t
        }
    }
}

enum VoicePrompts {
    static func read(_ name: String) throws -> String {
        var locations = [Bundle.main.resourceURL]
        #if SWIFT_PACKAGE
        if !Bundle.main.bundlePath.hasSuffix(".app") { locations.append(Bundle.module.resourceURL) }
        #endif
        for case let base? in locations {
            let url = base.appendingPathComponent("Prompts").appendingPathComponent(name)
            if let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        throw MindFailure.message("缺少本机模型的指令文件，请重新打开完整的应用。")
    }
}

struct MindRequest {
    var instruction: String
    var input: String
    var grammar: String?
    var tokens = 52
    var history: [(request: String, result: String)] = []
    var verifying = false

    static func check(_ text: String, action: String) throws -> Self {
        try Self(instruction: VoicePrompts.read("consent.txt"),
                 input: "用户说：" + VoiceContext.verbatim(text) + "\n提议：" + VoiceContext.verbatim(action),
                 grammar: "root ::= \"做\" | \"等\"", tokens: 5, verifying: true)
    }

    func body() throws -> Data {
        var messages = [["role": "system", "content": instruction]]
        for turn in history {
            messages.append(["role": "user", "content": VoiceContext.verbatim(turn.request)])
            messages.append(["role": "assistant", "content": VoiceContext.verbatim(turn.result)])
        }
        messages.append(["role": "user", "content": input])
        var args: [String: Any] = [
            "messages": messages,
            "temperature": 0, "top_k": 1, "cache_prompt": true, "stream": true,
            "max_tokens": tokens, "chat_template_kwargs": ["enable_thinking": false],
            "id_slot": verifying ? 2 : grammar == nil ? 1 : 0
        ]
        if let grammar {
            args["grammar"] = grammar
            args["stop"] = ["\n"]
        }
        return try JSONSerialization.data(withJSONObject: args)
    }
}

/// Each read owns one cancellable client. The model is not interrupted by
/// shell input; closing this request drops the worker's outstanding sequence.
private final class SocketRead: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: Process?
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        let child = reader
        lock.unlock()
        if let child, child.isRunning { child.terminate() }
    }

    func request(_ content: Data?, on socket: URL, stream: @escaping @Sendable (String) -> Void) throws -> String {
        let child = Process()
        let output = Pipe()
        let input = Pipe()
        let endpoint = content == nil ? "health" : "v1/chat/completions"
        // -q ignores user curl configuration. Only our private filesystem socket is reachable.
        child.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        child.arguments = ["-q", "-fsSN", "--max-time", content == nil ? "2" : "50",
                           "--noproxy", "*", "--unix-socket", socket.path] +
            (content == nil ? [] : ["--header", "Content-Type: application/json", "--data-binary", "@-"]) +
            ["http://localhost/" + endpoint]
        child.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        child.standardOutput = output
        child.standardInput = input
        child.standardError = FileHandle.nullDevice
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try child.run()
            reader = child
        }
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            if child.isRunning { child.terminate() }
            lock.withLock { reader = nil }
        }
        if let content { try input.fileHandleForWriting.write(contentsOf: content) }
        try input.fileHandleForWriting.close()
        var buffer = Data()
        var text = ""
        var finished = false
        while true {
            let next = output.fileHandleForReading.availableData
            if lock.withLock({ cancelled }) { throw CancellationError() }
            if next.isEmpty { break }
            buffer.append(next)
            if buffer.count > 262_144 { throw MindFailure.badReply }
            guard content != nil else { continue }
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...end)
                guard line.hasPrefix("data:") else { continue }
                let value = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                if value == "[DONE]" { continue }
                guard let obj = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
                      let choice = (obj["choices"] as? [[String: Any]])?.first else { throw MindFailure.badReply }
                let delta = choice["delta"] as? [String: Any]
                if let part = delta?["content"] as? String, !part.isEmpty {
                    text += part
                    if text.count > 7200 { throw MindFailure.badReply }
                    stream(text)
                }
                if let reason = choice["finish_reason"] as? String {
                    guard reason == "stop" else { throw MindFailure.message("回复太长，没有执行未完成的内容。请缩小范围。") }
                    finished = true
                }
            }
        }
        child.waitUntilExit()
        guard child.terminationStatus == 0 else {
            throw child.terminationStatus == 28 ? MindFailure.timeout : MindFailure.boot
        }
        if content == nil {
            let status = try JSONSerialization.jsonObject(with: buffer) as? [String: Any]
            guard status?["status"] as? String == "ok" else { throw MindFailure.boot }
            return "ok"
        }
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard finished, !result.isEmpty else { throw MindFailure.badReply }
        return result
    }
}

protocol VoiceIntelligence: AnyObject {
    func generate(_ request: MindRequest, stream: @escaping @Sendable (String) -> Void) async throws -> String
}

/// One private on-device process. Separate cache slots keep interpreting,
/// drafting and checking a proposed action from evicting one another.
@MainActor
final class LocalMind: VoiceIntelligence {
    static let weights = "Qwen3.5-4B-Q4_K_M.gguf"
    private var process: Process?
    private var socket: URL?
    private var folder: URL?
    private var opening: Task<URL, Error>?
    private var epoch = 0
    private var warmed = false
    private var idle: Task<Void, Never>?
    private let waitNanos: UInt64 = 300 * 1_000_000_000

    func shutdown() {
        epoch += 1
        opening?.cancel()
        opening = nil
        idle?.cancel()
        idle = nil
        warmed = false
        let child = process, temp = folder
        process = nil
        folder = nil
        socket = nil
        if let child, child.isRunning { child.terminate() }
        // Unlink only our socket; the app may exit before a background cleanup runs.
        if let temp {
            _ = unlink(temp.appendingPathComponent("voice.sock").path)
            _ = rmdir(temp.path)
        }
    }

    private func deferSleep() {
        idle?.cancel()
        idle = Task { [weak self, waitNanos] in
            do { try await Task.sleep(nanoseconds: waitNanos) } catch { return }
            self?.shutdown()
        }
    }

    func warm() async throws {
        deferSleep()
        if process?.isRunning == true && warmed { return }
        let request = MindRequest(instruction: try VoicePrompts.read("route.txt"),
                                  input: "当前环境：桌面。\n用户说：取消",
                                  grammar: try VoicePrompts.read("tools.gbnf"))
        _ = try await generate(request) { _ in }
        _ = try await generate(.check("先不要放音乐", action: "播放音乐")) { _ in }
        warmed = true
    }

    func generate(_ request: MindRequest, stream: @escaping @Sendable (String) -> Void) async throws -> String {
        let socket = try await ready()
        try Task.checkCancellation()
        deferSleep()
        let data = try request.body()
        return try await Self.roundTrip(data, socket: socket, stream: stream)
    }

    private nonisolated static func roundTrip(_ data: Data?, socket: URL,
                                               stream: @escaping @Sendable (String) -> Void) async throws -> String {
        let read = SocketRead()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try read.request(data, on: socket, stream: stream)
            }.value
        } onCancel: { read.cancel() }
    }

    private func ready() async throws -> URL {
        if let opening { return try await opening.value }
        if let socket, process?.isRunning == true { return socket }
        shutdown()
        let generation = epoch
        let start = Task { @MainActor [weak self] () throws -> URL in
            guard let self, generation == self.epoch else { throw CancellationError() }
            return try await self.launch()
        }
        opening = start
        do {
            let socket = try await start.value
            guard generation == epoch else { throw CancellationError() }
            self.socket = socket
            opening = nil
            return socket
        } catch {
            if epoch == generation { shutdown() }
            throw error
        }
    }

    private func launch() async throws -> URL {
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent("work/freefall")
        let model = base.appendingPathComponent("models/" + Self.weights)
        let binary = URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
        guard fm.isExecutableFile(atPath: binary.path) else { throw MindFailure.missingRuntime }
        guard fm.isReadableFile(atPath: model.path) else { throw MindFailure.missingModel }
        let dir = base.appendingPathComponent("runtime").appendingPathComponent(String(UUID().uuidString.prefix(12)))
        let socket = dir.appendingPathComponent("voice.sock")
        guard socket.path.utf8.count < 104 else { throw MindFailure.boot }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        folder = dir
        let server = Process()
        server.executableURL = binary
        server.arguments = ["-m", model.path, "--host", socket.path, "--offline", "--parallel", "3", "-c", "18432",
                            "-ngl", "99", "-t", "4", "-tb", "4", "--no-webui", "--no-slots",
                            "--no-context-shift", "--reasoning", "off", "--cache-ram", "512",
                            "-fa", "on", "--jinja", "--log-disable"]
        server.currentDirectoryURL = dir
        server.environment = ["HOME": dir.path, "TMPDIR": dir.path, "XDG_CACHE_HOME": dir.path,
                              "LANG": "zh_CN.UTF-8", "PATH": "/usr/bin:/bin:/opt/homebrew/bin"]
        server.standardError = FileHandle.nullDevice
        server.standardOutput = FileHandle.nullDevice
        server.standardInput = FileHandle.nullDevice
        try server.run()
        process = server
        for _ in 0..<160 {
            try Task.checkCancellation()
            guard server.isRunning else { throw MindFailure.boot }
            if fm.fileExists(atPath: socket.path),
               let _ = try? await Self.roundTrip(nil, socket: socket, stream: { _ in }) {
                return socket
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        throw MindFailure.boot
    }
}
