import Foundation
import Combine
import FreefallCore
import FreefallClient

enum ShortTurn {
    case action(VoiceStep), listenForText(Bool), literal(String)
    case recipient(String), message(String, String), hint(String), help
}

/// Short, unmistakable local controls and literal data only. Everything
/// ambiguous or compositional must go to the language model.
@MainActor protocol ShortTurns: AnyObject {
    func read(_ text: String, dictating: Bool, player: Bool, reviewing: Bool) -> ShortTurn?
    func reset()
}

@MainActor final class VoiceConversation: ObservableObject {
    enum Phase { case idle, thinking, working, writing, glance, review, question, failed }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var line = "点一下麦克风，接着说就行"
    @Published private(set) var heard = ""
    @Published private(set) var fromSpeech = false
    @Published private(set) var card: VoiceCard?
    @Published private(set) var review: VoiceReview?
    @Published private(set) var held: [VoiceReview] = []
    @Published private(set) var actions: [VoiceStep] = []
    @Published private(set) var cursor = 0
    @Published private(set) var showingHelp = false
    @Published private(set) var listening = false
    @Published private(set) var openingMic = false
    @Published private(set) var dictating = false
    @Published private(set) var partial = ""
    @Published private(set) var level = 0.0
    @Published private(set) var warming = false
    @Published private(set) var ready = false
    @Published var draft = ""

    private let reasoner: VoiceReasoner
    private let workspace: VoiceWorkspace
    private let quick: ShortTurns
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var inactivity: Task<Void, Never>?
    private var turn = SpokenTurn()
    private var apps = SpokenApps()
    private var lastSound: Double?
    private var prediction: (text: String, app: TogetherApp?, context: VoiceContext, task: Task<Interpretation, Error>)?
    private var ticket = TurnPermit()
    private var approvedField: VoiceReview?
    private var previous: TogetherApp?
    private var previousAction = ""
    private var previousResult: VoiceCard?
    private var thread = DeskThread()
    // One bounded reference for follow-ups on the current topic. It goes
    // only to the writer, never to the tool planner or a suspended thread.
    private var reference = ""
    private var next: [(text: String, speechID: Int?)] = []
    private var clarify = ""
    private var recipient: String?
    private var manual = Set<UUID>()
    private struct SuspendedContext {
        var previous: TogetherApp?
        var action: String
        var result: VoiceCard?
        var visible: VoiceCard?
        var heard: String
        var spoken: Bool
        var thread: DeskThread
    }
    private var suspended: [UUID: SuspendedContext] = [:]
    private var answerable = false
    private var reviewBegan: TimeInterval = 0
    private var recognitionReview: UUID?
    private var speechInProgress = false

    /// Shell-owned hardware is never opened by recognition, planning, a
    /// permission result, the practice tests or a dialog reply.
    var closeMic: () -> Void = {}
    var ensureControl: () -> Bool = { false }
    var onEnd: () -> Void = {}
    var observe: ((String) -> Void)?
    private(set) var currentTurn = 0

    init(workspace: VoiceWorkspace, engine: VoiceIntelligence, quick: ShortTurns) {
        self.workspace = workspace
        self.reasoner = VoiceReasoner(engine: engine)
        self.quick = quick
    }

    var busy: Bool { phase == .thinking || phase == .working || phase == .writing || phase == .glance }
    var canStop: Bool { busy || review != nil || !held.isEmpty || recipient != nil || dictating }
    var presenting: Bool { !heard.isEmpty || card != nil || phase != .idle || showingHelp }
    var fieldTarget: String? { approvedField?.app?.name }
    var needsPermission: Bool { phase == .failed && ["辅助功能","屏幕录制","麦克风","输入监控"].contains(where: line.contains) }
    var canInterpose: Bool { review?.location != nil && review?.app != nil && held.count < TogetherSession.maxSuspended }
    var canRevise: Bool {
        guard let item = review, item.step.op == .put, item.location != nil, let result = previousResult else { return false }
        return Self.oneLine(result.text) == item.text
    }
    var voiceID: Int { turn.id }

    func warm(_ engine: LocalMind) async {
        warming = true
        defer { warming = false }
        do { try await engine.warm(); ready = true }
        catch is CancellationError { }
        catch { if !busy && heard.isEmpty { fail(error) } }
    }

    func preparingMic() { openingMic = true }

    func microphoneStarted(vocabulary: [String] = []) -> Int {
        apps = SpokenApps(vocabulary)
        lastSound = nil
        stopPrediction()
        openingMic = false
        let id = turn.reset()
        listening = true
        partial = ""
        recognitionReview = nil
        speechInProgress = false
        if review != nil { line = "说「确认」或「取消」" }
        else if !busy && recipient == nil { line = "在听，随时说「停」"; phase = .idle }
        touch()
        return id
    }

    func microphoneFailed(_ reason: String) {
        if listening { cancel() }
        silence()
        if review == nil && !busy { phase = .failed; line = reason }
    }

    func silence() {
        apps = SpokenApps()
        stopPrediction()
        lastSound = nil
        turn.reset()
        listening = false
        openingMic = false
        partial = ""
        level = 0
        if review != nil { line = "请在 15 秒内确认" }
        else if dictating { line = "已退出听写" }
        else if phase == .idle && heard.isEmpty { line = "点一下麦克风，接着说就行" }
        approvedField = nil
        dictating = false
        speechInProgress = false
        closeMic()
    }

    func inputLevel(_ value: Double, id: Int) {
        guard listening, id == turn.id else { return }
        level = value
        let now = ProcessInfo.processInfo.systemUptime
        if value > 0.03 {
            if now - (lastSound ?? 0) > 0.4, !speechInProgress {
                // Stamp a spoken approval at voice onset, not when a delayed
                // transcription finally becomes available.
                recognitionReview = review?.id
                speechInProgress = true
            }
            lastSound = now
            return
        }
        guard let since = lastSound, (0.16...0.44).contains(now - since), prediction == nil,
              ready, !busy, review == nil, recipient == nil, !dictating, !showingHelp else { return }
        let text = Self.sentence(partial)
        guard (4...510).contains(text.count), !text.hasPrefix("确认"), !text.hasPrefix("插队") else { return }
        let app = workspace.current
        let mode = context(in: app)
        // The model can work during the short end-of-speech pause. Nothing
        // from this task may observe the screen, present a review or act.
        let staged = Task { [reasoner] in try await reasoner.plan(text, in: mode) }
        prediction = (text, app, mode, staged)
        observe?("prepare")
    }

    private static func sentence(_ text: String) -> String {
        var clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasSuffix("。") { clean.removeLast() }
        return clean
    }

    private func context(in app: TogetherApp?) -> VoiceContext {
        VoiceContext(front: app?.name ?? "桌面", prior: previousAction, previousApp: previous?.name ?? "",
                     hasResult: previousResult != nil, hasSource: !reference.isEmpty, clarification: clarify,
                     appNames: workspace.spokenNames)
    }

    private func stopPrediction() {
        prediction?.task.cancel()
        prediction = nil
    }

    func speech(_ segment: SpokenSegment, id: Int) {
        guard id == turn.id, listening else { return }
        if !speechInProgress { recognitionReview = review?.id; speechInProgress = true }
        switch turn.receive(segment.text, from: segment.start, to: segment.end, final: segment.final, source: id) {
        case .none: if segment.final { speechInProgress = false }
        case .caption(let value):
            if let p = prediction, p.text != Self.sentence(value) { stopPrediction() }
            partial = value
            touch()
        case .stop:
            if segment.final { speechInProgress = false }
            partial = ""
            cancel()
        case .sentence(let value):
            speechInProgress = false
            partial = ""
            submit(value, spoken: true, heardFor: recognitionReview)
            stopPrediction()
        }
    }

    private func touch() {
        inactivity?.cancel()
        inactivity = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
            self?.clear()
        }
    }

    private func invalidate() {
        stopPrediction()
        ticket.invalidate()
        work?.cancel()
        timeout?.cancel()
        work = nil
        timeout = nil
        ticket = TurnPermit()
        currentTurn += 1
        review = nil
        answerable = false
        actions = []
        cursor = 0
    }

    func cancel(clearStack: Bool = false) {
        invalidate()
        quick.reset()
        next = []
        recipient = nil
        clarify = ""
        approvedField = nil
        dictating = false
        workspace.reset()
        if clearStack { held = []; manual = []; suspended = [:] }
        if let current = held.last { manual.insert(current.id) }
        if phase == .writing { card = nil }
        phase = .idle
        line = held.isEmpty ? "已停止" : "已停下，点「继续」回到上一件"
        observe?("cancel")
    }

    func clear() {
        cancel(clearStack: true)
        inactivity?.cancel()
        silence()
        previous = nil
        previousResult = nil
        thread.reset()
        reference = ""
        previousAction = ""
        card = nil
        heard = ""
        fromSpeech = false
        draft = ""
        showingHelp = false
        line = "点一下麦克风，接着说就行"
    }

    func dismissCard() {
        if phase == .writing { cancel() }
        card = nil
        if !busy && review == nil { phase = .idle; line = "可以接着说" }
    }

    func showHelp() {
        guard !busy, review == nil else { return }
        showingHelp.toggle()
        if showingHelp { card = nil }
    }

    func userTookOver() {
        if review != nil || phase == .glance || phase == .working || phase == .thinking || (phase == .writing && cursor + 1 < actions.count) {
            cancel()
            line = "你在操作，我先停下"
        }
        if dictating { dictating = false; approvedField = nil; line = "输入位置已变，已退出听写" }
    }

    var canCorrect: Bool {
        !heard.isEmpty && draft.isEmpty && review == nil && !busy && !dictating
    }

    func correctHeard() {
        guard canCorrect else { return }
        let text = heard
        if phase == .question {
            work?.cancel()
            quick.reset()
            recipient = nil
            timeout?.cancel()
            clarify = ""
        }
        edit(text)
        showingHelp = false
        phase = .idle
        line = "改好后按回车，刚才的内容不会自动重做"
    }

    func edit(_ text: String) {
        if draft == text { return }
        if listening || openingMic { silence() }
        if busy { cancel() }
        draft = text
        touch()
    }

    func sendDraft(first: Bool = false) {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if first && !canInterpose { line = "请先处理一件待续任务"; return }
        let value = draft
        draft = ""
        submit(value, first: first)
    }

    func submit(_ raw: String, spoken: Bool = false, first: Bool = false, heardFor: UUID? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        touch()
        let key = TogetherApps.key(text)
        if VoiceBoundary.end.contains(key) { clear(); onEnd(); return }
        if VoiceBoundary.stop.contains(key) { cancel(); return }
        if ["确认", "确认执行", "确认输入", "确认点击"].contains(key) {
            guard let choice = review, !spoken || (heardFor == choice.id && ProcessInfo.processInfo.systemUptime - reviewBegan > 0.35),
                  answerable, (key != "确认输入" || [.dir,.put].contains(choice.step.op)),
                  (key != "确认点击" || choice.step.op == .click)
            else { if !busy { line = "没有可确认的这一步" }; return }
            approve(choice.id)
            return
        }
        if key == "确认发送" || key == "发送" || key == "直接发" {
            if !busy { line = "只准备草稿，不会代发。请在目标应用核对后发送。" }
            return
        }
        if key == "继续" && !held.isEmpty && (!busy || phase == .glance) && review == nil { resume(); return }
        if (phase == .working || phase == .thinking), !first,
           !["不对","改成","等等","换成","等一下"].contains(where: key.hasPrefix) {
            if next.count < 3 { next.append((text, spoken ? turn.id : nil)) } else { line = "先等等，已经有三句在排队" }
            return
        }
        let jump = first || key.hasPrefix("插队") || key.hasPrefix("插个队")
        if !jump, let item = review, item.step.op.writes {
            respondToReview(text, spoken: spoken, item: item)
            return
        }
        var request = text
        if jump {
            guard canInterpose, let old = review else { line = "当前没有能暂存的步骤，或已满五件"; return }
            if !first {
                let count = key.hasPrefix("插个队") ? 3 : 2
                request = String(request.dropFirst(count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            }
            guard !request.isEmpty else { line = "想先做什么？"; return }
            // Keep only the plan and its origin. Never carry approval or a live element.
            let pending = VoiceReview(step: old.step, app: old.app, location: old.location, element: nil,
                                      text: old.text, title: old.title)
            held.append(pending)
            suspended[pending.id] = .init(previous: previous, action: previousAction, result: previousResult,
                                          visible: card, heard: heard, spoken: fromSpeech, thread: thread)
            reference = ""
        }
        let current = workspace.current
        if let pin = approvedField, pin.app != current { dictating = false; approvedField = nil }
        var mode = context(in: current)
        mode.detour = jump
        let immediate = quick.read(request, dictating: dictating, player: VoiceDestination.music(current), reviewing: review != nil)
        if case .action(let s) = immediate, s.op == .cancel { cancel(); return }
        let prepared: Task<Interpretation, Error>?
        if spoken, !jump, case nil = immediate, let p = prediction, p.app == current, p.context == mode,
           p.text == Self.sentence(request) {
            prepared = p.task
            prediction = nil
        } else { prepared = nil }
        invalidate()
        let token = ticket
        if !dictating { workspace.reset() }
        showingHelp = false
        card = nil
        heard = request
        fromSpeech = spoken
        line = "正在理解…"
        phase = .thinking
        clarify = ""
        if case .help = immediate {
            phase = .idle
            showingHelp = true
            line = "说出目标，不用记口令"
            next = []
            return
        }
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try token.check()
                let plan: VoicePlan
                var dictationText = false
                switch immediate {
                case .action(let step): plan = VoiceBoundary.validated(VoicePlan([step]), spoken: request, context: mode)
                case .recipient(let who):
                    self.recipient = who
                    self.phase = .question
                    self.line = "想给\(who)说什么？"
                    self.expireMessage()
                    self.drain()
                    return
                case .message(let who, let content):
                    self.recipient = nil
                    self.present(VoiceCard(title: "给\(who)的草稿", text: content, recipient: who, source: "未发送"),
                                 request: request, continuing: false)
                    self.complete("已拟好，尚未发送", token, reading: true)
                    return
                case .listenForText(let on):
                    try await self.bindDictation(on, app: current, ticket: token)
                    return
                case .literal(let body):
                    dictationText = spoken && self.dictating
                    plan = VoicePlan(.dir, body)
                case .hint(let note):
                    self.recipient = nil
                    self.phase = .question; self.line = note; self.next = []; return
                case .help: return
                case nil:
                    let interpreted: Interpretation
                    if let prepared {
                        self.observe?("prepared final")
                        interpreted = try await withTaskCancellationHandler { try await prepared.value }
                            onCancel: { prepared.cancel() }
                    } else { interpreted = try await self.reasoner.plan(request, in: mode) }
                    try token.check()
                    self.ready = true
                    let grounded = spoken ? self.apps.resolve(interpreted.plan, transcript: request) : interpreted.plan
                    plan = grounded == interpreted.plan ? grounded : VoiceBoundary.validated(grounded, spoken: request, context: mode)
                    self.observe?("model " + plan.key)
                }
                try token.check()
                self.recipient = nil
                let requestForWriter: String
                if !mode.clarification.isEmpty, plan.steps.count == 1, let step = plan.steps.first,
                   step.op.content, !VoiceBoundary.prohibited.contains(where: TogetherApps.key(mode.clarification).contains) {
                    requestForWriter = "之前的问题：" + mode.clarification + "\n现在的补充或新要求：" + request
                } else { requestForWriter = request }
                try await self.run(plan, request: requestForWriter, origin: current, ticket: token, dictationText: dictationText)
            } catch is CancellationError { }
            catch { if token.current { self.fail(error) } }
        }
    }

    // Only the real, exact approval path in submit() can apply a review.
    // Freeze its button while interpreting new words, then retire its ID.
    private func respondToReview(_ text: String, spoken: Bool, item: VoiceReview) {
        work?.cancel()
        answerable = false
        phase = .thinking
        line = "在听你的新要求…"
        let token = ticket
        work = Task { [weak self] in
            guard let self else { return }
            let reply = (try? await self.reasoner.whileReviewing(text, step: item.step.op)) ?? .wait
            guard !Task.isCancelled, token.current, self.review?.id == item.id else { return }
            self.work = nil
            guard self.workspace.current == item.app else {
                self.cancel()
                self.line = "窗口已变，没有执行。"
                return
            }
            self.phase = .review
            self.timeout?.cancel()
            self.observe?("review " + reply.rawValue)
            switch reply {
            case .detour where self.canInterpose:
                self.submit(text, spoken: spoken, first: true)
            case .replace:
                self.invalidate()
                self.phase = .idle
                self.submit(text, spoken: spoken)
            case .abandon:
                self.cancel()
            case .revise where self.canRevise:
                self.revisePreview(text, spoken: spoken, original: item)
            default:
                self.next = []
                self.pending(VoiceReview(step: item.step, app: item.app, location: item.location, element: item.element,
                                         text: item.text, title: item.title))
                self.line = reply == .detour ? "已暂存五件，先处理一件吧" : "还没执行。请单独说「确认」或「取消」"
            }
        }
    }

    /// A draft revision may only produce another preview in the same
    /// document. The generated text is never interpreted as a command.
    private func revisePreview(_ text: String, spoken: Bool, original: VoiceReview) {
        invalidate()
        heard = text
        fromSpeech = spoken
        card = nil
        phase = .thinking
        line = "正在改稿…"
        let token = ticket
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try token.check()
                try await self.run(VoicePlan([VoiceStep(.last), VoiceStep(.put)]),
                                   request: text, origin: original.app, ticket: token,
                                   dictationText: false, revising: original)
            } catch is CancellationError { }
            catch { if token.current { self.fail(error) } }
        }
    }

    private func expireMessage() {
        let id = currentTurn
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 35_000_000_000) } catch { return }
            if let self, id == self.currentTurn { self.cancel(); self.line = "草稿等待超时，已忘记收件人" }
        }
    }

    private func bindDictation(_ on: Bool, app: TogetherApp?, ticket: TurnPermit) async throws {
        approvedField = nil
        dictating = false
        guard on else { complete("已退出听写", ticket); return }
        guard listening else { throw MindFailure.message("要连续听写，请点麦克风后说「开始听写」。") }
        guard let app, !VoiceBoundary.riskySurface(app.name), ensureControl() else {
            throw MindFailure.message("请在文稿里点好输入位置，确认辅助功能已授权。")
        }
        let preview = try await workspace.execute(.init(.dir, "听写"), material: "", target: app, ticket: ticket)
        try ticket.check()
        guard case .review(let pin) = preview else { throw MindFailure.interrupted }
        approvedField = pin
        dictating = true
        complete("正在听写到\(app.name) · 说「停止听写」结束", ticket)
    }

    private func run(_ plan: VoicePlan, request: String, origin: TogetherApp?, ticket: TurnPermit,
                     dictationText: Bool, revising: VoiceReview? = nil) async throws {
        actions = plan.steps
        var target = origin
        var material = ""
        var note = ""
        var changedSurface = false
        for (index, step) in plan.steps.enumerated() {
            try ticket.check()
            cursor = index
            line = step.title
            phase = .working
            switch step.op {
            case .cancel: cancel(); return
            case .ask:
                phase = .question
                let words = TogetherApps.key(request)
                if ["发出去","发过去","直接发","代发"].contains(where: words.contains) {
                    line = "消息只会留作草稿。你想让我帮谁拟一段什么话？"
                } else if VoiceBoundary.prohibited.contains(where: words.contains) {
                    line = "这类操作需要你亲自完成。我可以帮你解释步骤或整理文字。"
                } else if words.contains("都取消") || words.contains("取消掉") {
                    line = "我不能替你取消预约或订单，可以先帮你拟一条改期说明。"
                } else if VoiceBoundary.riskySurface(target?.name ?? "") {
                    line = "这里不自动读取。你可以直接口述要处理的文字。"
                } else {
                    line = "你指哪一项？告诉我应用名、选中的文字，或者想得到什么结果。"
                    clarify = String(request.prefix(85))
                    next = []
                    if let question = try? await reasoner.clarify(clarify), ticket.current, phase == .question {
                        line = question
                    }
                    return
                }
                next = []
                return
            default: break
            }
            if step.op == .sel || step.op == .page || step.op == .copy {
                if changedSurface { try await Task.sleep(nanoseconds: 180_000_000) }
                try ticket.check()
                if step.op == .page { line = "正在看这一页…" }
                let result = try await workspace.execute(step, material: "", target: target, ticket: ticket)
                try ticket.check()
                guard case .material(let body) = result else { throw MindFailure.badReply }
                material = body
                if step.op == .copy { continue }
            }
            if step.op.content {
                // Do not send natural-language model output back into the planner.
                phase = .writing
                let title = step.op == .msg ? "给\(step.arg)的草稿" : step.title
                line = "正在整理…"
                let input = step.op == .last ? reference : material
                let sameSource = (step.op == .page || step.op == .sel) && !reference.isEmpty && input == reference
                if VoiceArithmetic.relevant(request, earlier: step.op == .last ? thread.requests : [], source: input) {
                    line = "正在核对数字…"
                }
                let result: VoiceCard
                do {
                    result = try await reasoner.write(step, request: request, material: input, prior: previousResult,
                                                      history: thread, sameSource: sameSource) { [weak self] body in
                        Task { @MainActor [weak self] in
                            guard let self, ticket.current, self.phase == .writing, self.cursor == index else { return }
                            self.card = VoiceCard(title: title, text: body, source: "生成中")
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch let detail as VoiceNeedsDetail {
                    try ticket.check()
                    next = []
                    card = nil
                    phase = .question
                    line = detail.question
                    clarify = String(request.prefix(100))
                    return
                }
                catch {
                    guard ticket.current && [.page,.sel].contains(step.op) && Self.requestsSummary(request) else { throw error }
                    let bullets = DeskDigest.bullets(input)
                    guard !bullets.isEmpty else { throw error }
                    result = VoiceCard(title: "原文要点", text: bullets.joined(separator: "\n"), source: "本机摘录 · 生成未完成")
                }
                try ticket.check()
                present(result, request: request, continuing: step.op == .last || sameSource)
                if step.op == .page || step.op == .sel { reference = String(input.prefix(1200)) }
                material = result.text
                note = result.recipient == nil ? "可以接着改，或直接说下一件事" : "草稿已备好，尚未发送"
                continue
            }
            if step.op == .back || step.op == .open {
                guard workspace.current == target else { throw MindFailure.message("前台应用已变化，未切换。") }
                let name = step.op == .open ? step.arg : previous?.name
                guard let name, !name.isEmpty else { throw MindFailure.message("还没有可以切回的应用。") }
                let outcome = try await workspace.execute(.init(.open,name), material: "", target: target, ticket: ticket)
                try ticket.check()
                guard case .done(let status) = outcome else { throw MindFailure.interrupted }
                if let from = target, workspace.current != from { previous = from }
                target = workspace.current
                approvedField = nil
                dictating = false
                changedSurface = true
                note = status
                continue
            }
            if step.needsAccess && !ensureControl() {
                throw MindFailure.message("需要辅助功能或输入监控权限，允许后请再说一次。")
            }
            if step.op == .put && material.isEmpty { material = previousResult?.text ?? "" }
            if step.op == .put { material = Self.oneLine(material) }
            if dictationText, step.op == .dir, let anchor = approvedField, dictating, listening {
                guard anchor.app == target else { throw MindFailure.interrupted }
                let draft = VoiceReview(step: step, app: anchor.app, location: anchor.location,
                                        element: anchor.element, text: step.arg, title: anchor.title)
                note = try await workspace.apply(draft, ticket: ticket)
                try ticket.check()
                continue
            }
            let op = try await workspace.execute(step, material: material, target: target, ticket: ticket)
            try ticket.check()
            switch op {
            case .done(let result):
                if step.op == .tab {
                    if target != workspace.current { previous = target }
                    target = workspace.current
                    dictating = false
                    approvedField = nil
                }
                changedSurface = true
                note = result
            case .review(let item):
                if let original = revising {
                    guard item.step.op == .put, item.app == original.app, item.location == original.location else {
                        throw MindFailure.message("文档已变，新稿留在这里，没有写入。")
                    }
                }
                next = []
                pending(item)
                return
            case .material: throw MindFailure.badReply
            }
        }
        if let last = plan.steps.last {
            previousAction = [.find,.click,.tab,.dir,.msg,.put].contains(last.op) ? last.op.rawValue : last.key
        }
        let visit = plan.steps.count == 1 && [.open, .back, .tab].contains(plan.steps[0].op)
        complete(note, ticket, visit: visit, reading: plan.steps.last?.op.content == true)
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: "  ")
    }
    private static func requestsSummary(_ text: String) -> Bool {
        ["摘要","概括","总结","提炼","要点"].contains(where: text.contains)
    }

    private func pending(_ item: VoiceReview) {
        phase = .review
        review = item
        line = listening ? "说「确认」或「取消」" : "请在 15 秒内确认"
        reviewBegan = ProcessInfo.processInfo.systemUptime
        answerable = true
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            if self?.review?.id == item.id { self?.cancel(); self?.line = "确认已过期，没有执行" }
        }
    }

    func approve(_ id: UUID) {
        guard let item = review, item.id == id, answerable,
              ProcessInfo.processInfo.systemUptime - reviewBegan < 15 else { return }
        answerable = false
        review = nil
        timeout?.cancel()
        phase = .working
        let token = ticket
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let message = try await self.workspace.apply(item, ticket: token)
                try token.check()
                if item.step.op == .put { self.card = nil }
                self.complete(message, token)
            } catch is CancellationError { }
            catch { if token.current { self.fail(error) } }
        }
    }

    private func present(_ result: VoiceCard, request: String, continuing: Bool) {
        if !continuing { reference = "" }
        thread.remember(request: request, result: result.text, continuing: continuing)
        previousResult = result
        card = result
    }

    private func complete(_ message: String, _ token: TurnPermit, visit: Bool = false, reading: Bool = false) {
        guard token.current else { return }
        phase = .idle
        line = message
        actions = []
        observe?("done " + message)
        guard let task = held.last, !manual.contains(task.id), next.isEmpty else { drain(); return }

        // An instant return hides the very window the user asked to see.
        // Allow a look or a follow-up. Touching another window cancels the return.
        guard visit || reading else { resume(); return }
        let front = workspace.current
        let seconds = reading ? min(12, max(4, (card?.text.count ?? 0) / 8)) : 2
        phase = .glance
        line = "\(message) · \(seconds) 秒后返回"
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) } catch { return }
            guard let self, token.current, self.phase == .glance, self.held.last?.id == task.id else { return }
            guard !self.speechInProgress, self.partial.isEmpty, self.draft.isEmpty, self.workspace.current == front else {
                self.cancel()
                return
            }
            self.resume()
        }
    }

    private func drain() {
        guard !next.isEmpty && !busy && review == nil else { return }
        while !next.isEmpty {
            let first = next.removeFirst()
            if let id = first.speechID, id != turn.id || !listening { continue }
            submit(first.text, spoken: first.speechID != nil)
            return
        }
    }

    func requestInsertion() {
        guard !busy, review == nil, let card, !card.text.isEmpty else { return }
        invalidate()
        let token = ticket, target = workspace.current
        phase = .working
        line = "正在核对输入框…"
        let text = Self.oneLine(card.text)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard self.ensureControl() else { throw MindFailure.message("需要辅助功能或输入监控权限。") }
                let result = try await self.workspace.execute(.init(.put), material: text, target: target, ticket: token)
                try token.check()
                guard case .review(let r) = result else { throw MindFailure.interrupted }
                self.pending(r)
            } catch is CancellationError { }
            catch { if token.current { self.fail(error) } }
        }
    }

    func discard(_ id: UUID) {
        if phase == .glance && held.last?.id == id { cancel() }
        if let i = held.firstIndex(where: { $0.id == id }) {
            if manual.remove(id) != nil && i > 0 { manual.insert(held[i-1].id) }
            suspended[id] = nil
            held.remove(at: i)
        }
    }

    func resume() {
        guard (!busy || phase == .glance), review == nil, let old = held.last else { return }
        invalidate()
        let token = ticket
        phase = .working
        line = "正在回到" + (old.app?.name ?? "上一件")
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.workspace.restore(old, ticket: token)
                try token.check()
                guard self.held.last?.id == old.id, self.ensureControl() else { throw MindFailure.interrupted }
                let reread = try await self.workspace.execute(old.step, material: old.text, target: old.app, ticket: token)
                try token.check()
                guard self.held.last?.id == old.id, case .review(let fresh) = reread,
                      fresh.app == old.app, fresh.location == old.location else { throw MindFailure.interrupted }
                if let context = self.suspended[old.id] {
                    self.previous = context.previous
                    self.previousAction = context.action
                    self.previousResult = context.result
                    self.heard = context.heard
                    self.fromSpeech = context.spoken
                    self.thread = context.thread
                    self.reference = ""
                    self.card = context.visible
                }
                self.discard(old.id)
                self.pending(fresh)
            } catch is CancellationError { }
            catch { if token.current { self.fail(error) } }
        }
    }

    private func fail(_ error: Error) {
        if let top = held.last { manual.insert(top.id) }
        if phase == .writing { card = nil }
        phase = .failed
        line = error.localizedDescription
        next = []
        approvedField = nil
        dictating = false
        observe?("failed " + line)
    }
}
