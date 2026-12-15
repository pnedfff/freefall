import AppKit
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// A synthetic screen crosses the real Swift -> Python -> Vision -> Swift path.
/// Never start the input tap or a screen stream; all actions use the simulation.
@Suite struct VisionSessionTests {
    @Test(.enabled(if: BrainProcessTests.hasVenv))
    @MainActor func findsChineseTextInDryRun() async throws {
        let brain = BrainProcess()
        let port = BrainProcessTests().freePort()
        brain.install = .init(python: BrainProcessTests.venvPython)
        brain.logURL = BrainProcessTests().scratchLog("vision")
        defer { brain.stop() }
        let preferred = "ws://127.0.0.1:\(port)/v1/session"
        func ensure() async -> BrainProcess.Outcome {
            await withCheckedContinuation { continuation in
                brain.ensure(brainURL: preferred, providerSpec: "vision:zh", keys: [:]) {
                    continuation.resume(returning: $0)
                }
            }
        }
        let outcome = await ensure()
        try #require(outcome == .started, "\(outcome): \(brain.logTail())")
        let endpoint = try #require(brain.visionURL)
        #expect(endpoint.port == port)
        let pid = brain.process?.processIdentifier
        let reused = await ensure()
        #expect(reused == .started && brain.visionURL == endpoint && brain.process?.processIdentifier == pid)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 460,
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 460).fill()
        ("搜索" as NSString).draw(at: NSPoint(x: 300, y: 270),
                               withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        var cfg = SessionConfig()
        cfg.brainURL = endpoint
        cfg.captureEnabled = false
        cfg.singleRequest = true
        let session = ClientSession(config: cfg)
        defer { session.close() }
        var actions: [String] = []
        var end: TaskUpdated?
        session.connection.onOpen = { [weak session] in
            session?.send(EventType.sessionCreate, SessionCreate(displays: [], mode: .dryRun, inputBackend: "none"))
        }
        session.connection.onEvent = { [weak session] in session?.handle($0) }
        session.events.connected = { [weak session] hello in
            guard let session else { return }
            #expect(hello.provider == "vision:zh" && hello.decider == "local")
            #expect(session.connection.sentFrames == 0)
            let display = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 800, heightPt: 460, scale: 1)
            session.sendFrame(CapturedFrame(jpeg: jpeg, seq: 1, ts: 0, width: 800, height: 460,
                                            display: display, changedRect: nil))
            session.sendText("点击 搜索")
        }
        session.events.commandDone = { cmd, out in
            #expect(out.ok && cmd.mode == "dry-run")
            actions.append(cmd.line)
        }
        session.events.task = { event in
            if event.state == "done" || event.state == "stopped" { end = event }
        }
        session.connection.connect()
        for _ in 0..<300 where end == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        let result = try #require(end)
        #expect(result.state == "done", "\(result.notes ?? [])")
        try #require(actions.count == 2)
        let point = try #require(CommandParser.parse(actions[0])?.command?.point)
        #expect(actions[0].hasPrefix("click ") && (310...370).contains(point.x) && (134...198).contains(point.y))
        #expect(session.executor.postedCount == 0)
    }
}
