import AppKit
import Carbon
import AVFoundation
import Combine
import FreefallCore
import FreefallClient
import SwiftUI

@main
struct VoiceApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        if #available(macOS 26.0, *) {
            if CommandLine.arguments.contains("--verify-local") {
                app.setActivationPolicy(.prohibited)
                Task { @MainActor in await check() }
                app.run()
                return
            }
            let delegate = VoiceDelegate()
            app.setActivationPolicy(.accessory)
            app.delegate = delegate
            withExtendedLifetime(delegate) { app.run() }
        } else {
            let alert = NSAlert()
            alert.messageText = "随声需要 macOS 26 或更高版本。"
            alert.runModal()
        }
    }

    /// A command-line smoke test on the packaged executable. No desktop adapter.
    @MainActor private static func check() async {
        let engine = LocalMind()
        var code: Int32 = 1
        do {
            try await engine.warm()
            let brain = VoiceReasoner(engine: engine)
            let answer = try await brain.plan("把我选出来的这几句改得通俗点", in: VoiceContext(front: "文稿"))
            guard answer.plan.key == "sel" else { throw MindFailure.badReply }
            let result = try await brain.write(.init(.sel), request: "把这句换成自然的中文，保留数字。",
                                              material: "The train leaves at 14:35.", prior: nil, stream: { _ in })
            print("PLAN", answer.plan.key, "RESULT", result.text)
            guard result.text.contains("14:35") || result.text.contains("14：35") else { throw MindFailure.badReply }
            code = 0
        } catch { print("Verification failed:", error.localizedDescription) }
        engine.shutdown()
        exit(code)
    }
}

final class SoundPanel: NSPanel {
    var escape: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { escape() }

    init() {
        super.init(contentRect: NSRect(x: 0,y: 0,width: VoicePanelView.width,height: 160),
                   styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "Freefall 随声"
        level = .floating
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        hasShadow = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
    }

    func embed(_ content: VoicePanelView) {
        let host = NSHostingView(rootView: content)
        // Measure the first frame before showing the panel. With no sizing
        // options AppKit reports 0×0 until the first geometry callback.
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        fit(host.intrinsicContentSize.height)
        host.sizingOptions = []
    }

    func fit(_ height: CGFloat) {
        guard height.isFinite, height > 0, abs(frame.height - ceil(height)) > 0.4 else { return }
        var rect = frame
        rect.size.height = ceil(height)
        if let area = screen?.visibleFrame {
            rect.origin.y = max(area.minY, min(area.maxY - rect.height, rect.minY))
        }
        setFrame(rect, display: true)
        invalidateShadow()
    }
}

@available(macOS 26.0, *)
@MainActor final class VoiceDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem?
    private let model = LocalMind()
    private let mic = VoiceMic()
    private var panel: SoundPanel?
    private let space = MacWorkspace()
    private lazy var speech = VoiceConversation(workspace: space, engine: model, quick: ConversationShortcuts())
    private var hotkey: VoiceKey?
    private var tap: UserInputTap?
    private var opening: Task<Void, Never>?
    private var label: AnyCancellable?
    private var generation = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = status
        status.button?.target = self
        status.button?.action = #selector(toggle)
        status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        label = speech.$listening.sink { [weak status] on in
            let image = NSImage(systemSymbolName: on ? "waveform.circle.fill" : "waveform.circle",
                                accessibilityDescription: "随声")
            image?.isTemplate = true
            status?.button?.image = image
            status?.button?.setAccessibilityLabel(on ? "随声，正在聆听" : "Freefall 随声")
        }
        hotkey = VoiceKey { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panel?.isVisible != true { self.show() }
                self.audio()
            }
        }
        speech.closeMic = { [weak self] in self?.stopInput() }
        speech.ensureControl = { [weak self] in self?.arm() == true }
        speech.onEnd = { [weak self] in self?.hide() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(hide),
                                                            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(hide),
                                                            name: NSWorkspace.screensDidSleepNotification, object: nil)
        show()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hide()
        hotkey = nil
        model.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(); return true
    }

    @objc private func toggle() {
        if NSApp.currentEvent?.type == .rightMouseUp { menu(); return }
        if panel?.isVisible == true { hide() } else { show() }
    }

    private func show() {
        if let panel, panel.isVisible { return }
        let p = SoundPanel()
        let content = VoicePanelView(state: speech, hotkey: hotkey?.registered == true,
                                     microphone: { [weak self] in self?.audio() },
                                     settings: { [weak self] in self?.menu() },
                                     close: { [weak self] in self?.hide() },
                                     resize: { [weak p] height in p?.fit(height) })
        p.embed(content)
        if let monitor = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = monitor.visibleFrame
            p.setFrameOrigin(NSPoint(x: area.midX - p.frame.width/2, y: area.minY + 26))
        }
        p.escape = { [weak self] in
            guard let self else { return }
            if self.speech.canStop { self.speech.cancel(clearStack: true) } else { self.hide() }
        }
        panel = p
        p.orderFrontRegardless()
        Task { [weak self] in
            guard let self, self.panel === p else { return }
            await self.speech.warm(self.model)
        }
    }

    @objc private func hide() {
        speech.clear()
        tap?.stop(); tap = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func stopInput() {
        generation += 1
        opening?.cancel()
        opening = nil
        mic.stop()
    }

    private func audio() {
        if speech.listening || opening != nil { speech.silence(); return }
        speech.preparingMic()
        generation += 1
        let epoch = generation
        opening = Task { [weak self] in
            guard let self else { return }
            var id = -1
            let names = self.space.spokenNames
            do {
                try await self.mic.start(vocabulary: names, onSegment: { [weak self] in self?.speech.speech($0, id: id) },
                                         level: { [weak self] in self?.speech.inputLevel($0, id: id) },
                                         onError: { [weak self] in self?.speech.microphoneFailed($0) })
                guard epoch == self.generation else { return }
                self.opening = nil
                id = self.speech.microphoneStarted(vocabulary: names)
            } catch is CancellationError { }
            catch {
                guard epoch == self.generation else { return }
                self.opening = nil
                self.speech.microphoneFailed(error.localizedDescription)
            }
        }
    }

    private func arm() -> Bool {
        guard AXPermission.trusted else { return false }
        if tap != nil { return true }
        let t = UserInputTap(clock: SessionClock())
        t.agentBusy = { [weak self] in self?.speech.canStop == true }
        t.onDecision = { [weak self] decision, input in
            DispatchQueue.main.async {
                guard let self else { return }
                switch decision {
                case .killAll: self.hide()
                case .interrupt:
                    if [.flagsChanged,.mouseMove,.keyUp,.mouseUp].contains(input.kind) { return }
                    if input.kind == .keyDown, self.panel?.isKeyWindow == true { return }
                    if input.kind != .keyDown, self.panel?.frame.contains(NSEvent.mouseLocation) == true { return }
                    self.speech.userTookOver()
                case .ignore: break
                }
            }
        }
        guard t.start() else { return false }
        tap = t
        return true
    }

    private func menu() {
        let popup = NSMenu()
        func add(_ title: String, _ action: Selector, _ tag: Int = 0) {
            let choice = popup.addItem(withTitle: title, action: action, keyEquivalent: "")
            choice.tag = tag
            choice.target = self
        }
        add("辅助功能 · 点击和输入", #selector(access(_:)), 1)
        add("屏幕录制 · 读取当前窗口", #selector(access(_:)), 2)
        add("麦克风 · 连续说话", #selector(access(_:)), 3)
        add("输入监控 · 双击 Esc 停止", #selector(access(_:)), 4)
        popup.addItem(.separator())
        add("结束并清除本次对话", #selector(hide))
        add("退出随声", #selector(quit))
        popup.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    @objc private func access(_ sender: NSMenuItem) {
        let panes = [1:"Privacy_Accessibility",2:"Privacy_ScreenCapture",3:"Privacy_Microphone",4:"Privacy_ListenEvent"]
        guard let dest = panes[sender.tag] else { return }
        speech.cancel(clearStack: true)
        speech.silence()
        if sender.tag == 1 && !AXPermission.trusted { _ = AXPermission.check(prompt: true) }
        if sender.tag == 2 && !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if sender.tag == 3 && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + dest) { NSWorkspace.shared.open(url) }
    }
}

private final class VoiceKey {
    let action: () -> Void
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    private(set) var registered = false
    init(_ action: @escaping () -> Void) {
        self.action = action
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard InstallEventHandler(GetApplicationEventTarget(), { _, e, data in
            guard let data, let e else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == OSType(0x4656_4F58), identifier.id == 1 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<VoiceKey>.fromOpaque(data).takeUnretainedValue().action()
            return noErr
        }, 1, &event, me, &handler) == noErr else { return }
        registered = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey | shiftKey),
            EventHotKeyID(signature: OSType(0x4656_4F58),id:1), GetApplicationEventTarget(), 0, &ref) == noErr
    }
    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
