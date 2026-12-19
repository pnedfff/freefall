import AppKit
import AVFoundation
import Combine
import FreefallClient
import FreefallCore
import Security
import Speech

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }

    func retry(for provider: String) -> HistoryRetry? {
        HistoryRetry(id: id, title: title, state: state, provider: provider)
    }

    /// Explain the previous version's generic local rejection without rewriting history.
    var displayNotes: [String] {
        if state == "stopped", steps.isEmpty, notes == ["试试「查找 搜索」「点击 搜索」「向下滚动」或「输入 你好」。"],
           let issue = LocalVision.draftIssue(title, provider: LocalVision.providerName) {
            return [issue]
        }
        return notes
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String), captureFailed }

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    static let shared = AppState()

    /// Starts as a dry run on every launch; a real mode is picked each time.
    @Published var mode: InputMode = .dryRun {
        didSet { if mode != oldValue { resetSession() } }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky") } }
    @Published var countdown: Int { didSet { defaults.set(countdown, forKey: "countdown") } }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var letModelSeeFreefall: Bool { didSet { defaults.set(letModelSeeFreefall, forKey: "seeFreefall") } }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published private(set) var retrySourceID: String?
    @Published private(set) var lastRetry: (source: String, result: String)?
    @Published private(set) var retryFailure: (id: String, message: String)?
    @Published var listening = false
    /// One line about voice input (permission, nothing heard, the time limit).
    @Published var voiceNote: String?
    /// Set when the talk key may not work; the microphone button still does.
    @Published var talkKey: TalkKey.Binding? = .preferred
    var talkLabel: String { talkKey?.label ?? "麦克风" }
    var hotkeyNote: String? {
        if talkKey == nil { return "快捷键已占用，请点麦克风说话，或直接打字。" }
        return talkKey == .preferred ? nil : "已避开快捷键冲突。按住说话，松开修改。"
    }
    /// Bumped when the draft should take the keyboard focus.
    @Published var draftFocus = 0
    @Published var live = false
    @Published var liveDetail: String?
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults = UserDefaults.standard
    let overlay = OverlayController()
    let brain = BrainProcess()
    let screenAccess = ScreenAccess()
    var pendingText: [String] = []
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic = MicStreamer()
    var audioSeq: UInt32 = 0
    var confirmStarted: [String: Date] = [:]
    var dictation = Dictation()
    let speech = SpeechCapture()
    var dictationBase = ""
    var dictationWrote = ""
    /// Shows the draft after the talk key is released (set by the app delegate).
    var presentDraft: () -> Void = {}
    var openCodexForm: (String) -> Void = { _ in }
    var pasteCodexTable: () -> Void = {}
    @Published var formIsOpen = false
    var canOpenForm: Bool { formIsOpen || (!retryBusy && session == nil) }
    /// The open 「一起做」 session, if any. While it is open it has the
    /// microphone to itself and no other request starts.
    @Published var together: TogetherController?
    static let togetherBusy = "「一起做」会话进行中。请在它的浮窗里说或输入，或先结束会话。"
    /// Closes the session's window (set by the app delegate).
    var closeTogetherWindow: () -> Void = {}
    var connectTicket = 0
    /// Brain task ids restart at 1 in every session; history keeps sessions apart with this prefix.
    var sessionTag = ""
    let brainOps = DispatchQueue(label: "ai.freefall.app.brain")
    var idleWork: DispatchWorkItem?

    init() {
        let d = UserDefaults.standard
        brainURL = d.string(forKey: "brainURL") ?? Freefall.defaultBrainURL
        let p = LocalVision.canonical(d.string(forKey: "provider"))
        provider = p
        model = LocalVision.isLocal(p) ? LocalVision.model : d.string(forKey: "model") ?? LocalVision.defaultModel(provider: p)
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        countdown = d.object(forKey: "countdown") as? Int ?? 3
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeFreefall = d.bool(forKey: "seeFreefall")
        onboarded = d.bool(forKey: "onboarded")
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        tasks = HistoryStore.load()
        closeOpenTasks()  // nothing from the last launch is still running or queued
    }

    var providerSpec: String { LocalVision.spec(provider: provider, model: model) }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        LocalVision.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// The picked provider's Keychain account, nil when it has no key. 本机识屏 never touches the Keychain.
    var keyAccount: String? { LocalVision.keyAccount(provider: provider) }

    /// Keychain keys handed to the brain we start, as environment variables of that process only.
    func keychainKeys() -> [String: String] {
        var out: [String: String] = [:]
        for account in LocalVision.keyAccounts(provider: provider) {
            if let v = KeychainStore.read(account: account) { out[account] = v }
        }
        return out
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        guard let account = keyAccount, !KeychainStore.has(account: account) else { return nil }
        return "\(provider) 需要 API 密钥，请在 设置 > 模型 中填写。"
    }

    /// Picker choice: the provider with its default model. Nothing connects until the next request.
    func selectProvider(_ name: String) {
        provider = name
        model = LocalVision.defaultModel(provider: name)
        if live, !LocalVision.allowsLive(provider: name) { endLive(notify: true) }
        brainSettingsChanged()
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.lazy.filter { $0.state == "done" || $0.state == "stopped" }.prefix(3)) }

    var retryBusy: Bool {
        together != nil || formIsOpen || retrySourceID != nil || live || listening || dictation.phase != .idle || demo == .running ||
            status == .connecting || !pendingText.isEmpty || tasks.contains { $0.state == "active" || $0.state == "queued" }
    }

    /// Both history surfaces use a new preview session. Do not clear the user's draft.
    @discardableResult
    func retry(_ request: HistoryRetry, edited: String? = nil) -> Bool {
        guard !retryBusy, let task = tasks.first(where: { $0.id == request.id }),
              task.retry(for: provider) == request,
              let text = request.previewText(edited: edited, currentProvider: provider) else { return false }
        mode = .dryRun
        retrySourceID = request.id
        retryFailure = nil
        lastRetry = nil
        pendingText = [text]
        connect()
        return true
    }

    // MARK: - Session

    /// Start the local brain if needed (and allowed), then open the session.
    /// Only a request calls this (ask, the dry run, Live); nothing connects at launch.
    func connect() {
        idleWork?.cancel()
        session?.close()
        session = nil
        connectTicket += 1
        let ticket = connectTicket
        status = .connecting
        switch LocalVision.connectPlan(provider: provider, model: model, brainURL: brainURL, autoStart: autoStartBrain) {
        case .refuse(let why):
            refuse(why)
        case .useAsIs:
            openSession()
        case .start(let spec, let readsKeychain, let port):
            brainNote = brain.running ? nil : "正在启动本机服务"
            let url = brainURL
            let keys = readsKeychain ? keychainKeys() : [:]
            // After any stop that brainSettingsChanged queued, so the old brain is gone first.
            brainOps.async { [self] in
                DispatchQueue.main.async { [self] in
                    guard ticket == connectTicket else { return }
                    brain.ensure(brainURL: url, providerSpec: spec, keys: keys) { [weak self] outcome in
                        guard let self, ticket == self.connectTicket else { return }
                        switch outcome {
                        case .started:
                            self.brainNote = nil
                            self.openSession()
                        case .alreadyRunning:
                            if let why = LocalVision.refusal(provider: self.provider, startedByApp: false, port: port) {
                                self.refuse(why)
                                return
                            }
                            self.brainNote = "正在使用已在运行的服务：\(url)"
                            self.openSession()
                        case .failed(let why):
                            self.refuse(why)
                        }
                    }
                }
            }
        }
    }

    /// No usable brain: say why and drop what was waiting for it.
    func refuse(_ why: String) {
        if live { endLive(notify: false) }
        session?.close()
        session = nil
        brainNote = why
        overlay.model.showError(why)
        status = .unreachable(why)
        failPending(why)
    }

    /// Close the session, which also stops screen capture. The next request reconnects.
    func disconnect() {
        retrySourceID = nil
        idleWork?.cancel()
        connectTicket += 1  // a brain start still under way opens nothing
        session?.close()
        session = nil
        status = .off
        brainNote = nil
        label = .idle
        if ![.error, .done, .idle].contains(overlay.model.state) { overlay.model.set(state: .idle, text: "") }
    }

    /// The mode, the provider, the model or a key changed: nothing asked for
    /// under the old settings may run under the new ones. Stops the running
    /// task, drops queued requests and closes the session.
    func resetSession(_ why: String = "设置已更改，预演已取消。") {
        if live { endLive(notify: true) }
        pendingText.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil
        }
        session?.userStop()
        disconnect()
        if closeOpenTasks() { HistoryStore.save(tasks) }
    }

    /// Mark tasks still "active" or "queued" as stopped; true when any were.
    @discardableResult
    func closeOpenTasks() -> Bool {
        var changed = false
        for i in tasks.indices where tasks[i].state == "active" || tasks[i].state == "queued" {
            tasks[i].state = "stopped"
            tasks[i].ended = tasks[i].ended ?? Date()
            changed = true
        }
        return changed
    }

    /// A key or the model changed: the brain we started must not keep the old
    /// ones. It is stopped here and started again by the next request.
    func brainSettingsChanged() {
        endTogether()
        resetSession()
        brainOps.async { [self] in brain.stop() }
    }

    private func noteRetryFailure(_ why: String) {
        if let source = retrySourceID { retryFailure = (lastRetry?.result ?? source, why) }
    }

    func failPending(_ why: String) {
        noteRetryFailure(why)
        retrySourceID = nil
        pendingText.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    /// A local session with nothing to do for a while is closed, so the screen
    /// is not captured between requests. Called whenever something happens.
    func touchIdle() {
        idleWork?.cancel()
        guard session != nil, LocalVision.isLocal(provider) else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self, let s = self.session else { return }
            let working = s.busy || self.current != nil || !self.pendingText.isEmpty || self.demo == .running
                || [.thinking, .working, .waiting].contains(self.label)
            if LocalVision.closesWhenIdle(provider: self.provider, live: self.live, working: working) {
                self.disconnect()
            } else {
                self.touchIdle()
            }
        }
        idleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + LocalVision.idleSeconds, execute: w)
    }

    func openSession() {
        session?.close()
        var cfg = SessionConfig()
        if LocalVision.isLocal(provider) {
            guard let url = brain.visionURL else {
                refuse("没有收到本机识屏服务的启动确认，请重试。")
                return
            }
            cfg.brainURL = url
        } else if let u = URL(string: brainURL) {
            cfg.brainURL = u
        }
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        // A history retry must not find its own row or capture the user's unsent draft.
        cfg.capture.includeOwnWindows = retrySourceID == nil && letModelSeeFreefall
        overlay.setVisibleToCapture(cfg.capture.includeOwnWindows)
        cfg.speakLive = true
        // 本机识屏: one request per session, and the screen is only captured once it is sent.
        cfg.singleRequest = LocalVision.isLocal(provider)
        if cfg.singleRequest {
            cfg.staleMs = 0
            cfg.capture.maxEdge = 1920
            if demo == .running {
                guard cfg.mode == .dryRun,
                      let window = NSApp.windows.first(where: { $0.identifier == OnboardingView.windowID && $0.isVisible }),
                      let id = CGWindowID(exactly: window.windowNumber), id != 0 else {
                    refuse(ScreenIssue.practiceUnavailable.message)
                    return
                }
                cfg.capture.practiceWindowID = id
            }
        }
        sessionTag = String(UUID().uuidString.prefix(8))
        let s = ClientSession(config: cfg, overlay: overlay)
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            if let why = LocalVision.refusal(provider: self.provider, startedByApp: self.brain.running, sessionProvider: created.provider) {
                self.refuse(why)
                return
            }
            if s.config.singleRequest && created.decider != "local" {
                self.refuse("当前判定器不是本机模式，已断开。")
                return
            }
            self.status = .connected
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.session?.sendText($0) }
            if self.live, LocalVision.allowsLive(provider: self.provider) {
                s.startLive(provider: LiveProviders.forApp(self.liveProvider))  // a reconnect keeps Live on
            }
            self.touchIdle()
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.brainNote = why
            self.overlay.model.showError(why)
            self.status = .unreachable(why)
            self.failPending(why)
            if self.closeOpenTasks() { HistoryStore.save(self.tasks) }
            if self.live { self.endLive(notify: false) }
        }
        s.events.captureFailed = { [weak self, weak s] issue in
            guard let self, let s, self.session === s else { return }
            self.noteRetryFailure(issue.message)
            self.resetSession(issue.message)
            guard issue != .practiceUnavailable else { return }
            self.screenAccess.report(issue)
            self.status = .captureFailed
            self.brainNote = issue.message
            self.overlay.model.showError(issue.message)
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if !l.on && self.live { self.endLive(notify: false) }
        }
        s.events.say = { [weak self] text in self?.demoSaid = text }
        s.events.label = { [weak self] l in
            self?.label = BuddyState(label: l.label)
            self?.touchIdle()
        }
        s.events.task = { [weak self, weak s] t in
            guard let self, let s, self.session === s else { return }
            self.taskUpdated(t)
        }
        s.events.error = { [weak self, weak s] event in
            // The service can reject the request before creating a task record.
            guard let self, let s, self.session === s, self.retrySourceID != nil, self.lastRetry == nil else { return }
            self.refuse(event.message)
        }
        s.events.commandDone = { [weak self] c, out in self?.commandDone(c, out) }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("Freefall: %@", $0) }
        status = .connecting
        session = s
        s.start()
    }

    func ask(_ text: String) {
        guard !formIsOpen else { voiceNote = "请先关闭填表窗口，再使用识屏。"; return }
        guard together == nil else { voiceNote = Self.togetherBusy; return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, LocalVision.draftIssue(t, provider: provider) == nil else { return }
        cancelListening()
        if LocalVision.isLocal(provider) {
            // One request per session: a new one replaces whatever was running or still waiting.
            if session != nil || status == .connecting { resetSession("已被新的指令取代。") }
            pendingText = [t]
            connect()
        } else if let session, status == .connected {
            session.sendText(t)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(t)
            if status != .connecting { connect() }
        }
        draft = ""
        voiceNote = nil
        touchIdle()
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Always dry-run. With 本机识屏 only the practice window is visible to the reader.
    func runDemo() {
        guard !formIsOpen else { demo = .failed("请先关闭填表窗口，再使用识屏。"); return }
        guard together == nil else { demo = .failed(Self.togetherBusy); return }
        if let missing = missingKey {
            demo = .failed(missing + "也可以返回上一步改用本机识屏或演示模型。")
            return
        }
        demo = .running
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [LocalVision.tryPhrase]
        connect()
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let planned = tasks.first { $0.id == recordID(t.task_id) }?.steps.filter { !$0.line.hasPrefix("done ") }.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "预演没有完成就停止了。")
        forcedMode = nil
        disconnect()  // the next request connects in the mode the user picked
    }

    func stop() {
        if retrySourceID != nil || LocalVision.isLocal(provider) {
            resetSession("已停止。")
            return
        }
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        session?.userStop()
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    /// Cloud models only: 本机识屏 never starts it.
    func setLive(_ on: Bool) {
        if on && formIsOpen { voiceNote = "请先关闭填表窗口，再开启实时模式。"; return }
        if on && together != nil { voiceNote = Self.togetherBusy; return }
        if on == live { return }
        if !on { endLive(notify: true); return }
        guard LocalVision.allowsLive(provider: provider) else {
            voiceNote = "本机识屏没有实时模式。请点麦克风说话，或直接打字。"
            return
        }
        cancelListening()
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        mic.onChunk = { [weak self] c in
            guard let self, self.live else { return }
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
        }
        do { try mic.start() } catch {
            overlay.model.showError("麦克风不可用")
            return
        }
        live = true
        liveDetail = "启动中"
        if let session, status == .connected { session.startLive(provider: LiveProviders.forApp(liveProvider)) } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        mic.stop()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    // MARK: - Push to talk

    /// Push to talk: hold ⌃⌥Space, or click the microphone. Speech is
    /// recognised on this Mac and only fills the draft; Return or 发送 sends
    /// it. No session is opened and nothing is streamed to the brain. In Live
    /// mode the mic is already open.
    func startListening() {
        // With 「一起做」 open the talk key and the microphone button are its microphone switch.
        if let together { together.toggleMicrophone(); return }
        guard !live else { return }
        voiceNote = nil
        dictate(.press(SpeechCapture.access()))
    }

    func stopListening() { dictate(.release) }

    func cancelListening() { dictate(.cancel) }

    /// The onboarding button: show the permission prompts now. Records nothing.
    func requestVoiceAccess() {
        SpeechCapture.requestAccess { [weak self] access in
            if case .blocked(let why) = access { self?.voiceNote = why.text } else { self?.voiceNote = nil }
        }
    }

    func dictate(_ event: Dictation.Event) {
        for effect in dictation.handle(event) {
            switch effect {
            case .requestAccess(let token):
                SpeechCapture.requestAccess { [weak self] access in self?.dictate(.authorized(token: token, access)) }
            case .startRecording(let token):
                openMicrophone(token)
            case .stopRecording(let token):
                speech.finish()
                listeningEnded()
                dictateLater(Dictation.finishGrace, .graceOver(token: token))
            case .abort:
                speech.abort()
                listeningEnded()
            case .draft(let text):
                // Stop writing once the user has edited (or sent) the draft.
                guard draft == dictationWrote else { break }
                draft = dictationBase + (LocalVision.isLocal(provider) ? LocalVision.spaced(text) : text)
                dictationWrote = draft
                if speech.microphoneOpen { overlay.model.transcript(text) }
            case .notice(let why):
                voiceNote = why.text
            case .present:
                presentDraft()
            }
        }
        listening = dictation.phase == .recording
    }

    func dictateLater(_ seconds: Double, _ event: Dictation.Event) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.dictate(event) }
    }

    func openMicrophone(_ token: Int) {
        dictationBase = draft
        dictationWrote = draft
        do {
            try speech.start(
                onText: { [weak self] text, isFinal in self?.dictate(.heard(token: token, text: text, isFinal: isFinal)) },
                onError: { [weak self] in self?.dictate(.failed(token: token, .recognitionFailed)) },
                onLevel: { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } })
        } catch {
            let unsupported = (error as? SpeechCapture.Failure) == .unsupported
            dictate(.failed(token: token, unsupported ? .unsupported : .micUnavailable))
            return
        }
        overlay.model.set(state: .listening)
        dictateLater(Dictation.maxSeconds, .limit(token: token))
    }

    /// The microphone is closed: take the listening look off the overlay.
    func listeningEnded() {
        overlay.model.setMicLevel(0)
        if overlay.model.bubble?.style == .transcript { overlay.model.bubble = nil }
        if overlay.model.state == .listening, !live { overlay.model.set(state: .idle, text: "") }
    }

    // MARK: - Task bookkeeping

    func recordID(_ taskID: String) -> String { sessionTag.isEmpty ? taskID : "\(sessionTag)-\(taskID)" }

    func taskUpdated(_ t: TaskUpdated) {
        let id = recordID(t.task_id)
        if let i = tasks.firstIndex(where: { $0.id == id }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? Date() }
        } else {
            tasks.insert(TaskRecord(id: id, title: t.title, state: t.state, started: Date(), mode: effectiveMode.rawValue, notes: t.notes ?? []), at: 0)
        }
        HistoryStore.save(tasks)
        if let source = retrySourceID, lastRetry == nil { lastRetry = (source, id) }
        demoProgress(t)
        let retryTask = retrySourceID != nil && lastRetry?.result == id
        if (session?.config.singleRequest == true || retryTask) && (t.state == "done" || t.state == "stopped") {
            disconnect()
        } else {
            touchIdle()
        }
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        guard let i = tasks.firstIndex(where: { $0.state == "active" }) else { return }
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) { tasks[i].steps[j] = s } else { tasks[i].steps.append(s) }
        touchIdle()
    }

    func clock(_ c: ClockReport) {
        for i in tasks.indices {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) {
                tasks[i].steps[j].see = c.obs
                tasks[i].steps[j].send = c.net
                tasks[i].steps[j].think = c.inf
                tasks[i].steps[j].act = c.disp
                tasks[i].steps[j].app = c.app
                tasks[i].steps[j].check = c.fb
                HistoryStore.save(tasks)
                return
            }
        }
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "点击").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "输入“\(t)”"
        case .click: return "点击"
        case .double: return "双击"
        case .press(let k): return "按键 \(k.joined(separator: "+"))"
        case .scroll: return "滚动"
        case .drag: return "拖动"
        case .move: return "定位目标"
        case .wait(let ms): return "等待 \(ms) 毫秒"
        case .say(let t): return "说：“\(t)”"
        case .done(let t): return t.isEmpty ? "完成" : t
        case .inspect: return "细看"
        default: return line
        }
    }
}

enum HistoryStore {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Freefall-CN")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord]) {
        if let d = try? JSONEncoder().encode(Array(t.prefix(200))) { try? d.write(to: url, options: .atomic) }
    }
}

/// API keys live in the login Keychain as generic passwords. They are never
/// read back into the UI, only "Saved in Keychain".
enum KeychainStore {
    static let service = "io.github.pnedfff.freefall"

    static func save(_ value: String, account: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked]
        return KeychainWrite.save(
            update: { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) },
            insert: { SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) }
        )
    }

    /// Only for handing the key to the brain process; never shown in the UI.
    static func read(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func has(account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnAttributes as String: true]
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete(account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        return SecItemDelete(q as CFDictionary) == errSecSuccess
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var accessibility = AXIsProcessTrusted()
    @Published var inputMonitoring = CGPreflightListenEventAccess()
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Published var speech = SFSpeechRecognizer.authorizationStatus() == .authorized
    /// Push to talk needs both.
    var voice: Bool { microphone && speech }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        inputMonitoring = CGPreflightListenEventAccess()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speech = SFSpeechRecognizer.authorizationStatus() == .authorized
    }
    static func open(_ pane: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
