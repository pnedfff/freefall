import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// Starting the local brain the way Freefall.app does. The live test needs the
/// repo's .venv (`make app` or `scripts/install.sh --brain`) and is skipped
/// without it. It binds 127.0.0.1 only, uses the scripted demo model and no keys.
@Suite(.serialized) struct BrainProcessTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().path
    static let venvPython = root + "/.venv/bin/python"
    static var hasVenv: Bool { FileManager.default.isExecutableFile(atPath: venvPython) }

    func scratchLog(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("freefall-test-\(name)-\(UUID().uuidString).log")
    }

    func freePort() -> Int {
        for _ in 0..<20 {
            let p = Int.random(in: 20000...40000)
            if !BrainProcess.listening(host: "127.0.0.1", port: p) { return p }
        }
        return 28765
    }

    @Test func readinessRejectsInvalidOrMissingPorts() throws {
        for message in ["", "8765\n", "FREEFALL_READY 0\n", "FREEFALL_READY 99999\n", "FREEFALL_READY 8765"] {
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(message.utf8))
            try pipe.fileHandleForWriting.close()
            #expect(BrainProcess.readPort(pipe.fileHandleForReading, until: Date().addingTimeInterval(1)) == nil)
        }
    }

    @Test(.enabled(if: BrainProcessTests.hasVenv)) @MainActor
    func occupiedPortStartsAndReusesOnlyOurOwnVisionChild() async throws {
        let occupied = BrainProcess(), local = BrainProcess()
        occupied.logURL = scratchLog("occupied")
        local.logURL = scratchLog("local")
        occupied.install = .init(python: Self.venvPython)
        local.install = .init(python: Self.venvPython)
        defer { local.stop(); occupied.stop() }
        let port = freePort()
        try #require(occupied.start(host: "127.0.0.1", port: port, providerSpec: "fake:demo", keys: [:]) == .started)
        let peer = occupied.process?.processIdentifier
        let preferred = "ws://127.0.0.1:\(port)/v1/session"
        var previous: URL?
        for _ in 0..<2 {
            let outcome = await withCheckedContinuation { continuation in
                local.ensure(brainURL: preferred, providerSpec: "vision:zh", keys: [:]) {
                    continuation.resume(returning: $0)
                }
            }
            try #require(outcome == .started, "\(outcome): \(local.logTail())")
            let endpoint = try #require(local.visionURL)
            #expect(endpoint.host == "127.0.0.1" && endpoint.port != port)
            if let previous { #expect(previous == endpoint) }
            previous = endpoint
        }
        local.stop()
        #expect(local.visionURL == nil)
        #expect(occupied.running && occupied.process?.processIdentifier == peer)
        #expect(BrainProcess.listening(host: "127.0.0.1", port: port))
    }

    @Test func notInstalledSaysWhatToRun() {
        let b = BrainProcess()
        b.install = BrainLaunch.Install(python: "/nonexistent/python", root: "/nonexistent")
        b.bundlePath = "/nonexistent/app/build/Freefall.app"
        b.logURL = scratchLog("missing")
        #expect(b.start(host: "127.0.0.1", port: freePort(), providerSpec: "fake:demo", keys: [:])
            == .failed(BrainLaunch.notInstalledMessage))
        #expect(!b.running)
    }

    @Test func brainThatExitsIsExplained() {
        let b = BrainProcess()
        b.install = BrainLaunch.Install(python: "/usr/bin/false")
        b.bundlePath = "/nonexistent/app/build/Freefall.app"
        b.logURL = scratchLog("exits")
        b.startTimeout = 5
        guard case .failed(let why) = b.start(host: "127.0.0.1", port: freePort(), providerSpec: "fake:demo", keys: [:]) else {
            Issue.record("expected a failure")
            return
        }
        #expect(why.contains("brain.log") || why.hasPrefix("The brain stopped"))
        #expect(!b.running)
    }

    @Test(.enabled(if: BrainProcessTests.hasVenv)) func startsTheRepoBrainAndStopsIt() {
        let b = BrainProcess()
        b.install = BrainLaunch.Install(python: Self.venvPython, root: Self.root)
        b.logURL = scratchLog("live")
        let port = freePort()
        let out = b.start(host: "127.0.0.1", port: port, providerSpec: "fake:demo", keys: ["OPENAI_API_KEY": ""])
        #expect(out == .started, "log: \(b.logTail())")
        #expect(b.running && b.spec == "fake:demo")
        #expect(BrainProcess.listening(host: "127.0.0.1", port: port))
        #expect(b.logTail().contains("provider=fake:demo"))
        b.stop()
        #expect(!b.running)
        Thread.sleep(forTimeInterval: 0.3)
        #expect(!BrainProcess.listening(host: "127.0.0.1", port: port))
    }
}
