import AppKit
import Combine
import FreefallClient
import FreefallCore

/// 「一起做」 in the app: gives the session its microphone (the same
/// on-device SpeechCapture as push to talk), its floating controls and its
/// kill switch. Everything it decides is in `TogetherSession`; everything it
/// does to another app goes through `TogetherRunner`.
final class TogetherController: ObservableObject {
    @Published private(set) var session = TogetherSession()
    @Published var draft = ""
    @Published private(set) var accessIssue: ControlAccess.Missing?
    @Published private(set) var requestedAccessibility = false
    private let access: ControlAccess

    var screenAccess: ScreenAccess { state.screenAccess }
    let runner: TogetherRunner
    private unowned let state: AppState
    private var tap: UserInputTap?
    private let clock = SessionClock()
    private var closed = false
    /// Called once, when the session is over.
    var onClose: () -> Void = {}

    init(state: AppState, access: ControlAccess = ControlAccess()) {
        self.state = state
        self.access = access
        runner = TogetherRunner(world: TogetherMac(overlay: state.overlay))
        var hooks = TogetherHooks()
        hooks.changed = { [weak self] session in self?.render(session) }
        hooks.requestAccess = { [weak self] token in
            // Shown only because the microphone was pressed; the answer never opens it.
            SpeechCapture.requestAccess { access in self?.runner.send(.authorized(token: token, access)) }
        }
        hooks.openMic = { [weak self] token in self?.openMicrophone(token) }
        hooks.closeMic = { [weak self] in self?.closeMicrophone() }
        hooks.mode = { [weak self] mode in
            if mode == .preview { self?.removeTap() }
        }
        hooks.close = { [weak self] in self?.finish() }
        runner.hooks = hooks
        state.overlay.model.onConfirm = nil
        state.overlay.model.onStop = { [weak self] in self?.runner.send(.stop) }
        runner.start()
    }

    // MARK: - What the window does

    /// The microphone button, or the talk key while the session is open: on, or off again.
    func toggleMicrophone() {
        guard !closed else { return }
        if session.mic == .off, !arm() { return }
        runner.send(.mic(SpeechCapture.access()))
    }

    /// Only edits in the command field take over from speech. Programmatic
    /// draft restoration must not stop the session or submit anything.
    func edit(_ text: String) {
        guard !closed, text != draft else { return }
        if session.mic != .off || session.phase == .working || session.confirm != nil {
            runner.send(.editing(text))
        }
        draft = text
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !closed else { return }
        guard TogetherGuide.isQuestion(text) || arm() else { return }
        draft = ""
        runner.send(.typed(text))
    }

    /// An explicit detour never silently degrades to replacing the task.
    func interpose() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, !text.isEmpty, session.canInterpose, arm(), session.canInterpose else { return }
        let depth = session.suspendedTasks.count
        runner.send(.interpose(text))
        if session.suspendedTasks.count > depth { draft = "" }
    }

    func discardSuspended(_ id: Int) {
        guard !closed else { return }
        runner.send(.discardSuspended(id: id))
    }

    func pauseOrResume() { runner.send(session.phase == .paused ? .resume : .pause) }

    func stop() { runner.send(.stop) }

    func answer(_ request: TogetherSession.Confirm, _ approved: Bool) {
        runner.send(.confirm(generation: request.generation, id: request.id, approved: approved))
    }

    /// Arming belongs to the start gesture, not a separate mode selector.
    /// Refusal preserves the draft. Granting permission never retries an action.
    private func arm() -> Bool {
        if let missing = access.missingForStart(installTap: installTap) {
            if session.mode == .operate { runner.send(.escapeTwice) }
            accessIssue = missing
            runner.send(.refused(missing.message))
            access.reportTrust()
            return false
        }
        accessIssue = nil
        if session.mode != .operate { runner.send(.setMode(.operate)) }
        return session.mode == .operate
    }

    /// The optional post-update setup has no start action, draft, tap, or mic.
    func setupAccessibility() {
        guard !closed, session.mode == .preview, session.items.isEmpty else { return }
        accessIssue = .accessibility
        requestAccess()
    }

    func requestAccess() {
        guard !closed, accessIssue == .accessibility else { return }
        requestedAccessibility = true
        access.requestAccessibility()
        runner.send(.refused("请在“隐私与安全性 → 辅助功能”中打开 Freefall。这里会自动检测。"))
        recheckAccess()
    }

    func recheckAccess(manual: Bool = false) {
        guard !closed, let issue = accessIssue else { return }
        if let missing = access.recheck(issue) {
            if missing != issue || manual {
                accessIssue = missing
                let help = manual && missing == .accessibility
                    ? "未检测到授权。开关已开？移除旧的 Freefall，再用「＋」添加“应用程序”里的 Freefall。"
                    : missing.message
                runner.send(.refused(help))
            }
            return
        }
        accessIssue = nil
        requestedAccessibility = false
        access.reportTrust()
        let ready = issue == .accessibility ? "辅助功能已生效。" : "输入监控已生效。"
        let next = draft.isEmpty ? "可以打字或点麦克风说话。" : "草稿已保留，点右侧箭头继续。"
        runner.send(.refused(ready + next))
    }

    func openSettings() {
        if let issue = accessIssue { PermissionsModel.open(issue.pane) }
    }

    /// The window was closed, the app is quitting, or another part of Freefall takes over.
    func shutdown() {
        guard !closed else { return }
        runner.send(.end)
        finish()
    }

    // MARK: - Microphone

    private func openMicrophone(_ token: Int) {
        do {
            try state.speech.start(
                onText: { [weak self] text, isFinal in self?.runner.send(.heard(token: token, text: text, isFinal: isFinal)) },
                onError: { [weak self] in self?.runner.send(.speechEnded(token: token)) },
                onLevel: { [weak self] level in DispatchQueue.main.async { self?.state.overlay.model.setMicLevel(level) } })
        } catch {
            let unsupported = (error as? SpeechCapture.Failure) == .unsupported
            runner.send(.micFailed(token: token, unsupported ? .unsupported : .micUnavailable))
        }
    }

    private func closeMicrophone() {
        state.speech.abort()
        state.overlay.model.setMicLevel(0)
    }

    // MARK: - Real input

    private func installTap() -> Bool {
        if tap != nil { return true }
        let t = UserInputTap(clock: clock)
        t.agentBusy = { [weak self] in
            guard let session = self?.runner.session else { return false }
            return session.phase == .working || session.confirm != nil
        }
        t.onDecision = { [weak self] decision, input in
            DispatchQueue.main.async { self?.userInput(decision, input) }
        }
        guard t.start() else { return false }
        tap = t
        return true
    }

    private func removeTap() {
        tap?.stop()
        tap = nil
    }

    /// Esc twice stops everything. A real key or click elsewhere takes over from a running step.
    private func userInput(_ decision: InputArbiter.Decision, _ input: ObservedInput) {
        switch decision {
        case .killAll:
            runner.send(.escapeTwice)
            shutdown()
        case .interrupt:
            if input.kind == .flagsChanged || (input.kind == .mouseMove && session.confirm != nil) { return }
            if Self.insideFreefall(input.kind) { return }
            runner.send(.userInput)
        case .ignore:
            break
        }
    }

    /// Typing in this window and clicking its buttons is talking to Freefall, not taking over.
    private static func insideFreefall(_ kind: ObservedInput.Kind) -> Bool {
        if kind == .keyDown { return NSApp.keyWindow != nil }
        let pointer = NSEvent.mouseLocation
        return NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(pointer) }
    }

    // MARK: - Showing

    private func render(_ next: TogetherSession) {
        session = next
        guard !closed else { return }
        let model = state.overlay.model
        if next.listening, !next.hearing.isEmpty {
            model.transcript(next.hearing)
        } else if model.bubble?.style == .transcript {
            model.bubble = nil
        }
        // The panel alone owns confirmations. The overlay only marks the target.
        if next.confirm != nil {
            model.set(state: .waiting, text: "请确认")
            return
        }
        switch next.phase {
        case .working:
            model.set(state: .working, text: String(next.status.prefix(28)))
        case .paused:
            model.set(state: .paused)
        default:
            if next.listening {
                model.set(state: .listening)
            } else if model.state == .listening || model.state == .working || model.state == .paused || model.state == .waiting {
                model.set(state: .idle, text: "")
            }
        }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        runner.stop()
        removeTap()
        state.speech.abort()
        let model = state.overlay.model
        model.setMicLevel(0)
        if model.bubble?.style == .transcript { model.bubble = nil }
        model.onConfirm = nil
        model.onStop = nil
        if ![.error, .done, .idle].contains(model.state) { model.set(state: .idle, text: "") }
        onClose()
    }
}

extension AppState {
    /// Nothing else may be under way: the session has the microphone and the confirmation pill to itself.
    var canStartTogether: Bool { together == nil && !retryBusy && session == nil && LocalVision.isLocal(provider) }

    /// Open the session. It starts in preview with the microphone closed, and connects to nothing.
    @discardableResult
    func startTogether() -> TogetherController? {
        if let together { return together }
        guard canStartTogether else {
            voiceNote = "请等当前操作结束后，再开始「一起做」。"
            return nil
        }
        cancelListening()
        let controller = TogetherController(state: self)
        controller.onClose = { [weak self] in self?.endTogether() }
        together = controller
        voiceNote = nil
        return controller
    }

    /// Close the session and everything it holds: microphone, input tap, pending confirmation, its window.
    func endTogether() {
        guard let controller = together else { return }
        together = nil
        controller.shutdown()
        closeTogetherWindow()
    }
}
