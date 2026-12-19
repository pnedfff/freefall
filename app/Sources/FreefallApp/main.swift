import AppKit
import Carbon
import FreefallClient
import FreefallCore
import SwiftUI

// Freefall: menu-bar app. The Drop lives on screen; this shell is the quiet
// utility around it (popover, onboarding, settings, history).
//
//   Freefall.app                      normal launch
//   Freefall --request-accessibility  post-update setup only; never start a command
//   FreefallApp --shot popover|onboarding|settings|history [--theme light|dark] [--frame-file PATH]
//                                     render one window with sample data for screenshots
//                                     (no brain connection, no microphone, no prompts)

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let state = AppState.shared
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var windows: [String: NSWindow] = [:]
    var formModel: CodexFormModel?
    /// The 「一起做」 session window; closing it ends the session.
    var togetherPanel: TogetherPanel?
    var hotkey: Hotkey?
    var labelObserver: Any?
    /// The app that was in front when the popover opened. Sending from the
    /// popover gives it the focus back first, so the request acts on that app
    /// and not on Freefall.
    var returnTo: NSRunningApplication?
    /// The talk key opened the popover (it took the focus from that app).
    var openedByKey = false

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.image(running: false)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.setAccessibilityLabel("Freefall")
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PopoverView(
            state: state, openSettings: { [weak self] in self?.show("settings") }, openHistory: { [weak self] in self?.show("history") },
            openPractice: { [weak self] in self?.show("practice") },
            openTogether: { [weak self] in self?.openTogether($0) },
            submit: { [weak self] in self?.submit($0) }))

        state.overlay.model.visible = state.showBuddy
        state.overlay.model.followPointer = state.followCursor
        state.overlay.show()
        labelObserver = state.$label.sink { [weak self] s in
            self?.statusItem?.button?.image = StatusIcon.image(running: s != .idle)
            self?.statusItem?.button?.setAccessibilityLabel(s == .idle ? "Freefall" : "Freefall，\(s.word)")
        }

        state.talkKey = TalkKey.choose(system: Hotkey.systemShortcuts()) { binding in
            let key = Hotkey(keyCode: UInt32(TalkKey.keyCode), modifiers: UInt32(binding.modifiers),
                             down: { [weak self] in self?.state.startListening() },
                             up: { [weak self] in self?.state.stopListening() })
            guard key.registered else { return false }
            hotkey = key
            return true
        }
        state.presentDraft = { [weak self] in self?.presentDraft() }
        state.openCodexForm = { [weak self] text in self?.showForm(text) }
        state.pasteCodexTable = { [weak self] in
            guard let self else { return }
            let draft = self.state.draft
            self.showForm(WeChatForm(draft) == nil ? "" : draft, paste: true)
        }
        state.closeTogetherWindow = { [weak self] in self?.closeTogether() }
        if LocalVision.isLocal(state.provider) { ControlAccess().reportTrust() }
        // Nothing connects or captures the screen until the user asks for something.
        if !state.onboarded {
            show("onboarding")
        } else if CommandLine.arguments.contains("--request-accessibility"), LocalVision.isLocal(state.provider),
                  !AXPermission.trusted, let controller = state.startTogether() {
            presentTogether(controller)
            controller.setupAccessibility()
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        formModel?.clear()
        state.endTogether()
        state.cancelListening()
        state.session?.close()
        state.brain.stop()  // only stops a brain this app started
    }

    @objc func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover(byKey: false) }
    }

    func showPopover(byKey: Bool) {
        guard let b = statusItem?.button, !popover.isShown else { return }
        let front = NSWorkspace.shared.frontmostApplication
        returnTo = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        openedByKey = byKey
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }

    /// The talk key was released (or voice input has something to say): show
    /// the draft in the popover with the keyboard focus, so it can be edited
    /// and sent with Return or 发送.
    func presentDraft() {
        showPopover(byKey: true)
        NSApp.activate(ignoringOtherApps: true)
        state.draftFocus += 1
    }

    /// Give the focus back to the app the user was in. Not when Freefall is
    /// no longer in front: a click on another app already chose where it goes.
    func handBack() {
        guard let app = returnTo else { return }
        returnTo = nil
        guard NSApp.isActive else { return }
        NSApp.yieldActivation(to: app)
        app.activate(options: [])
    }

    /// Return or 发送 in the popover. After the talk key, and always with
    /// 本机识屏 (it acts on the app in front), the popover closes and the
    /// focus goes back before the request is sent. A popover opened by hand
    /// with a cloud model stays open, as before.
    func submit(_ text: String) {
        if LocalVision.isLocal(state.provider), state.effectiveMode != .dryRun, returnTo == nil {
            state.voiceNote = "请先切到目标应用，再打开 Freefall。"
            return
        }
        guard popover.isShown, returnTo != nil, openedByKey || LocalVision.isLocal(state.provider) else {
            state.ask(text)
            return
        }
        let ticket = state.connectTicket
        let expected = returnTo?.processIdentifier
        state.cancelListening()
        popover.performClose(nil)
        handBack()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, ticket == self.state.connectTicket, !self.popover.isShown else { return }
            guard self.state.effectiveMode == .dryRun || NSWorkspace.shared.frontmostApplication?.processIdentifier == expected else {
                self.state.overlay.model.showError("目标窗口已变化，已取消操作。")
                return
            }
            self.state.ask(text)
        }
    }

    private func presentTogether(_ controller: TogetherController) {
        if togetherPanel == nil {
            let panel = TogetherPanel(controller: controller)
            panel.delegate = self
            togetherPanel = panel
        }
        togetherPanel?.orderFrontRegardless()
    }

    /// Only the explicit “开始说话” button requests the mic. A typed
    /// request uses the same session, without recording anything.
    func openTogether(_ first: String?) {
        let existing = togetherPanel != nil
        guard let controller = state.startTogether() else { return }
        let target = returnTo?.processIdentifier
        handBack()
        popover.performClose(nil)
        presentTogether(controller)
        guard !existing else { return }
        if let first {
            controller.draft = first
            // Let AppKit give focus back before a request like "输入…" binds to a field.
            if let target, NSWorkspace.shared.frontmostApplication?.processIdentifier != target {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak controller] in
                    guard let controller, controller.draft == first else { return }
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else {
                        controller.runner.send(.refused("前台应用变了。请核对目标后重新提交。"))
                        return
                    }
                    controller.submit()
                }
            } else {
                controller.submit()
            }
        } else {
            controller.toggleMicrophone()
        }
    }

    /// The session is over (ended by voice, by another mode, or at quit): take its window away.
    func closeTogether() {
        guard let panel = togetherPanel else { return }
        togetherPanel = nil
        panel.close()
    }

    func popoverDidClose(_ n: Notification) {
        if openedByKey { handBack() }  // dismissed without sending
        returnTo = nil
        openedByKey = false
    }

    func showForm(_ text: String, paste: Bool = false) {
        guard state.canOpenForm else { return }
        returnTo = nil
        popover.performClose(nil)
        if let existing = windows["form"] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let model = CodexFormModel(task: text, makePickup: { [weak self] in
            WeChatDesktop(screenVerified: self?.state.screenAccess.status == .verified)
        })
        model.available = { [weak self] in
            guard let self else { return false }
            return self.state.session == nil && !self.state.live && self.state.status != .connecting
        }
        formModel = model
        state.formIsOpen = true
        if paste { model.switchSource(true) }
        let view = CodexFormView(model: model) { [weak self] in self?.windows["form"]?.performClose(nil) }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Freefall · 交给 Codex"
        window.isReleasedWhenClosed = false
        window.delegate = self
        model.revealForm = { [weak window] in
            // Bring the result back only if the user hasn't switched to unrelated work.
            let front = NSWorkspace.shared.frontmostApplication
            guard NSApp.isActive || front?.bundleIdentifier == "com.tencent.xinWeChat" else { return }
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        window.center()
        windows["form"] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if paste { model.pasteTable() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === windows["form"], let model = formModel, model.saved == nil,
              !model.idle || model.stage == .review else { return true }
        let alert = NSAlert()
        alert.messageText = model.idle ? "关闭未保存的草稿？" : "停止任务并关闭？"
        alert.informativeText = "关闭会清空此窗口内的材料和草稿，原文件不变。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "关闭")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if let panel = togetherPanel, (notification.object as? NSWindow) === panel {
            // Closed by hand: the session ends with its window.
            togetherPanel = nil
            state.endTogether()
            return
        }
        guard let window = notification.object as? NSWindow, window === windows["form"] else { return }
        formModel?.clear()
        formModel = nil
        windows["form"] = nil
        state.formIsOpen = false
    }

    func show(_ name: String) {
        if name == "practice", windows[name]?.isVisible != true {
            guard state.onboarded, LocalVision.isLocal(state.provider), state.session == nil, state.status != .connecting else { return }
            state.demo = .idle
            windows[name] = nil
        }
        returnTo = nil  // a Freefall window takes the focus next
        popover.performClose(nil)
        if let w = windows[name] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = AppWindows.make(name, state: state) { [weak self] in
            self?.windows[name]?.close()
        }
        w.isReleasedWhenClosed = false
        w.center()
        windows[name] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum AppWindows {
    static func make(_ name: String, state: AppState, onboardingDone: @escaping () -> Void = {}) -> NSWindow {
        let view: AnyView
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        var title = "Freefall"
        switch name {
        case "onboarding":
            let resume = state.defaults.bool(forKey: "resumeScreenSetup")
            view = AnyView(OnboardingView(state: state, page: resume ? .screen : .microphone, finish: onboardingDone))
            style.insert(.fullSizeContentView)
        case "practice":
            view = AnyView(OnboardingView(state: state, page: .tryIt, practiceOnly: true, finish: onboardingDone))
            style.insert(.fullSizeContentView)
        case "settings":
            view = AnyView(SettingsView(state: state))
            title = "设置"
            style.insert(.fullSizeContentView)
        case "history":
            view = AnyView(HistoryView(state: state))
            title = "历史"
            style.insert(.fullSizeContentView)
        default:
            view = AnyView(PopoverView(state: state).background(.regularMaterial))
        }
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.styleMask = style
        w.title = title
        if name == "onboarding" || name == "practice" {
            w.identifier = OnboardingView.windowID
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        }
        if name == "settings" || name == "history" {
            // Quiet chrome like the mock: no visible title, content runs under the bar.
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
        }
        return w
    }
}

/// Menu-bar icon: Drop outline as a template image, plus a canopy dot while a task runs.
enum StatusIcon {
    static func image(running: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let k: CGFloat = 14 / 28
            let p = NSBezierPath()
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 2 + x * k, y: 2 + y * k) }
            p.move(to: pt(3, 3))
            p.line(to: pt(18.43, 7.34))
            p.appendArc(withCenter: pt(16, 16), radius: 9 * k, startAngle: atan2(7.34 - 16, 18.43 - 16) * 180 / .pi,
                        endAngle: atan2(18.43 - 16, 7.34 - 16) * 180 / .pi, clockwise: false)
            p.close()
            p.lineWidth = 1.4
            NSColor.black.setStroke()
            p.stroke()
            if running {
                NSColor(srgbRed: 1, green: 0.384, blue: 0.2, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 13, width: 4, height: 4)).fill()
            }
            return true
        }
        img.isTemplate = !running
        return img
    }
}

/// Global hotkey with press and release (push to talk), via Carbon.
final class Hotkey {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    let down: () -> Void
    let up: () -> Void
    /// False when the system refused the key (another program holds it).
    private(set) var registered = false

    init(keyCode: UInt32, modifiers: UInt32, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.down = down
        self.up = up
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return noErr }
            let hk = Unmanaged<Hotkey>.fromOpaque(data).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.down() } else { hk.up() }
            return noErr
        }, 2, &types, me, &handler)
        guard installed == noErr else { return }
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4646_4C4C), id: 1), GetApplicationEventTarget(), 0, &ref)
        registered = status == noErr && ref != nil
    }

    /// The system's own shortcuts and whether each is on, to warn about a clash. Read only.
    static func systemShortcuts() -> [TalkKey.SystemShortcut] {
        var out: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&out) == noErr, let list = out?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let code = d["kHISymbolicHotKeyCode"] as? Int, let mods = d["kHISymbolicHotKeyModifiers"] as? Int else { return nil }
            return TalkKey.SystemShortcut(keyCode: code, modifiers: mods, enabled: d["kHISymbolicHotKeyEnabled"] as? Bool ?? false)
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Entry

let argv = CommandLine.arguments
let app = NSApplication.shared
if let i = argv.firstIndex(of: "--shot"), i + 1 < argv.count {
    Shots.run(name: argv[i + 1], argv: argv)
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
