import Darwin
import Foundation
import FreefallCore

/// Starts the local brain when nothing listens on the brain port, and stops it
/// when the app quits. Keys come in as environment variables for the child
/// only; they are never written to disk. Output goes to
/// ~/Library/Logs/Freefall/brain.log.
public final class BrainProcess {
    public enum Outcome: Equatable {
        case alreadyRunning  // someone else's brain answered; we use it as is
        case started
        case failed(String)  // plain words for the UI
    }

    public private(set) var process: Process?
    public private(set) var spec: String?
    private var requestedPort: Int?
    /// Reported by our own child, distinct from the user's preferred port.
    public private(set) var boundPort: Int?

    public var visionURL: URL? {
        guard running, spec == LocalVision.brainSpec, let boundPort else { return nil }
        return URL(string: "ws://127.0.0.1:\(boundPort)/v1/session")
    }
    public var startTimeout: TimeInterval = 25
    /// Overrides for tests; the app uses the defaults.
    public var install: BrainLaunch.Install? = BrainProcess.readInstall()
    public var bundlePath = Bundle.main.bundlePath
    public var logURL = BrainProcess.defaultLogURL
    let queue = DispatchQueue(label: "ai.freefall.brain")

    public static var defaultLogURL: URL {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Freefall")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("brain.log")
    }

    /// ~/Library/Application Support/Freefall/brain.json, written by `make app`.
    public static var installURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Freefall/brain.json")
    }

    public static func readInstall() -> BrainLaunch.Install? {
        guard let d = try? Data(contentsOf: installURL) else { return nil }
        return try? JSONDecoder().decode(BrainLaunch.Install.self, from: d)
    }

    static var uvCandidates: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv", home + "/.cargo/bin/uv"]
    }

    public init() {}

    public var running: Bool { process?.isRunning == true }

    /// True when something accepts TCP connections on host:port.
    public static func listening(host: String, port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr(host == "::1" ? "127.0.0.1" : host)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r == 0
    }

    /// Make sure a brain answers at `brainURL`. Starts one with `providerSpec`
    /// when the URL is local and nothing listens; restarts our own child when
    /// the spec changed. Calls `done` on the main queue.
    public func ensure(brainURL: String, providerSpec: String, keys: [String: String],
                       done: @escaping (Outcome) -> Void) {
        guard let ep = BrainLaunch.localEndpoint(brainURL) else {
            DispatchQueue.main.async { done(.alreadyRunning) }  // remote brain: not ours to start
            return
        }
        queue.async { [self] in
            if running, spec != providerSpec || requestedPort != ep.port { stopNow() }
            if providerSpec == LocalVision.brainSpec {
                let outcome: Outcome = visionURL != nil ? .started :
                    start(host: "127.0.0.1", port: ep.port, providerSpec: providerSpec, keys: [:])
                DispatchQueue.main.async { done(outcome) }
                return
            }
            if Self.listening(host: ep.host, port: ep.port) {
                let mine = running
                DispatchQueue.main.async { done(mine ? .started : .alreadyRunning) }
                return
            }
            let outcome = start(host: ep.host, port: ep.port, providerSpec: providerSpec, keys: keys)
            DispatchQueue.main.async { done(outcome) }
        }
    }

    func start(host: String, port: Int, providerSpec: String, keys: [String: String]) -> Outcome {
        let cmd: BrainLaunch.Command
        do {
            cmd = try BrainLaunch.command(
                install: install ?? Self.readInstall(), bundlePath: bundlePath, uvCandidates: Self.uvCandidates,
                host: host, port: port, providerSpec: providerSpec,
                exists: { FileManager.default.fileExists(atPath: $0) })
        } catch {
            return .failed(BrainLaunch.notInstalledMessage)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        let ready = providerSpec == LocalVision.brainSpec ? Pipe() : nil
        p.arguments = cmd.arguments + (ready == nil ? [] : ["--app-local"])
        var env = ProcessInfo.processInfo.environment
        if providerSpec == "vision:zh" {
            // A GUI launched from a terminal must not inherit API routing or keys.
            env = env.filter { ["HOME", "USER", "PATH", "TMPDIR", "LANG", "LC_ALL"].contains($0.key) }
            env["PYTHONSAFEPATH"] = "1"
        }
        for (k, v) in keys where !v.isEmpty { env[k] = v }
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        let log = logURL
        FileManager.default.createFile(atPath: log.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: log) {
            p.standardOutput = h
            p.standardError = h
        }
        if let ready { p.standardOutput = ready }
        do {
            try p.run()
        } catch {
            return .failed("Could not start the brain (\(cmd.executable)): \(error.localizedDescription)")
        }
        process = p
        spec = providerSpec
        requestedPort = port
        boundPort = nil
        let deadline = Date().addingTimeInterval(startTimeout)
        if let ready {
            if let actual = Self.readPort(ready.fileHandleForReading, until: deadline), p.isRunning {
                boundPort = actual
                return .started
            }
        } else {
            while Date() < deadline && p.isRunning {
                if Self.listening(host: host, port: port) {
                    boundPort = port
                    return .started
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
        let tail = logTail()
        stopNow()
        return .failed(BrainLaunch.explain(logTail: tail, port: port))
    }

    /// Wait only for the child's readiness line. A listening TCP port alone is not proof.
    static func readPort(_ handle: FileHandle, until deadline: Date) -> Int? {
        var fd = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var data = Data()
        while data.count < 64 && Date() < deadline {
            let n = poll(&fd, 1, 100)
            if n < 0 && errno != EINTR { return nil }
            guard n > 0 else { continue }
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return nil }
            data.append(chunk)
            if let end = data.firstIndex(of: 10) {
                let line = String(decoding: data[..<end], as: UTF8.self)
                let prefix = "FREEFALL_READY "
                guard line.hasPrefix(prefix), let port = UInt16(line.dropFirst(prefix.count)), port != 0 else { return nil }
                return Int(port)
            }
        }
        return nil
    }

    func logTail(bytes: Int = 4000) -> String {
        guard let d = try? Data(contentsOf: logURL) else { return "" }
        return String(decoding: d.suffix(bytes), as: UTF8.self)
    }

    func stopNow() {
        guard let p = process else { return }
        if p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(3)
            while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        process = nil
        spec = nil
        requestedPort = nil
        boundPort = nil
    }

    /// Stop the brain we started (no-op for a brain someone else runs).
    public func stop() { queue.sync { stopNow() } }
}
