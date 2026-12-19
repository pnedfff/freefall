import Foundation

public enum TogetherTimer: Equatable, Sendable {
    case settled(Int)
    case quiet(Int)
    case micIdle(Int)
    case restartMic(Int)
    case confirm(generation: Int, id: Int)
    case operateIdle(Int)
}

/// One piece of work for the Mac. `probe` only looks (which app, where the
/// text is, which field has the focus); `commit` changes something.
public struct TogetherJob: Equatable, Sendable {
    public enum Stage: String, Equatable, Sendable { case probe, commit }
    public var generation: Int
    public var id: Int
    public var step: TogetherStep
    public var stage: Stage
    /// The app to act in; nil means the one in front.
    public var app: TogetherApp?
    /// The first job of a task that comes back from being set aside carries the id of that
    /// `SuspendedTask`: before it looks or acts, the runner checks the task is where it was.
    public var resumeID: Int? = nil

    public init(generation: Int, id: Int, step: TogetherStep, stage: Stage, app: TogetherApp? = nil) {
        self.generation = generation
        self.id = id
        self.step = step
        self.stage = stage
        self.app = app
    }
}

public enum TogetherRecovery: Equatable, Sendable {
    case refineTitle, checkScreen
}

public enum TogetherOutcome: Equatable, Sendable {
    /// The app a name means (probe), or the app now in front (commit).
    case app(TogetherApp)
    /// What was found, in words: "按钮「搜索」".
    case found(String)
    case selection(String)
    /// Done and read back; one line for the user.
    case done(String)
    case failed(String, recovery: TogetherRecovery? = nil)
}

/// 「一起做」, the pure half: one session that keeps listening, starts what
/// can be taken back while the sentence is still being said, and runs the
/// rest one step at a time. The app feeds it speech, typing, timers and
/// results, and performs the effects it returns.
///
/// Rules it keeps:
/// - Preview is the default and never issues a `commit` job.
/// - Unfinished speech only starts `probe` jobs and, in operate mode, a switch
///   to an app that is running and unambiguous. It never clicks or types.
/// - A click or typed text needs a confirmation of its own, every time.
/// - "等一下", "停", "取消", a change of mind, real input from the user, a
///   different app in front and a mode change all end the current generation:
///   nothing from before may act, and its late results are not used.
/// - A correction changes one step: the one it names, or the last one said.
///   It never brings back what was cancelled and never repeats what was done.
/// - "先做这一件" sets the task in hand aside, at most `maxSuspended` deep, and ends its
///   generation. Only what it still has to do is kept: no position, no approval, no job under
///   way. It comes back by itself only when the task that went first finishes; it then looks
///   again and asks again. A stop or a change of mode forgets every task that waits.
/// - Only a press on the microphone opens it. A permission answer never does.
public struct TogetherSession: Equatable, Sendable {
    public enum Mode: String, Equatable, Sendable { case preview, operate }
    public enum Phase: String, Equatable, Sendable { case idle, working, confirming, paused, ended }
    public enum Mic: String, Equatable, Sendable { case off, authorizing, listening }

    public struct Item: Equatable, Identifiable, Sendable {
        public enum State: String, Equatable, Sendable {
            case queued, probing, ready, confirming, running, done, failed, held, dropped
        }
        public let id: Int
        public internal(set) var step: TogetherStep
        public internal(set) var state: State = .queued
        public internal(set) var note = ""
        /// The app it acts in.
        public internal(set) var app: TogetherApp?
        var batch: Int
        /// From speech that is not a whole request yet.
        var draft: Bool
        /// The step with "它" and the carried text filled in.
        var resolved: TogetherStep?
        /// A late result can acknowledge the interrupted attempt, never an earlier
        /// attempt with the same ID, app and label after the user changed their mind.
        var commitGeneration: Int?
        /// Dropped only because a step before it failed. A correction does not take it for
        /// the last thing said, and brings it back only when it is a look right after that step.
        var stranded = false
        /// The task it belongs to. A correction never reaches a step of another one.
        var lane = 0
        /// It came back from being set aside as this `SuspendedTask`, and no job has said so yet.
        package internal(set) var resumeID: Int?

        init(id: Int, step: TogetherStep, batch: Int, draft: Bool) {
            self.id = id
            self.step = step
            self.batch = batch
            self.draft = draft
        }

        /// Not finished and not set aside.
        public var isOpen: Bool {
            switch state {
            case .queued, .probing, .ready, .confirming, .running: return true
            default: return false
            }
        }
    }

    public struct Confirm: Equatable, Sendable {
        public var generation: Int
        public var id: Int
        public var summary: String
    }

    struct Found: Equatable, Sendable {
        var text: String
        var app: TogetherApp?
    }

    public enum Event: Equatable, Sendable {
        case mic(Dictation.Access)  // the microphone button or the talk key: on, or off again
        case authorized(token: Int, Dictation.Access)  // the permission prompts were answered
        case micFailed(token: Int, Dictation.Notice)  // the microphone would not open
        case heard(token: Int, text: String, isFinal: Bool)
        case speechEnded(token: Int)  // the recogniser gave up without a result
        case editing(String)  // transient keyboard input; never a request or an approval
        case typed(String)
        case interpose(String)  // "先做这一件": this request goes first, the task in hand waits for it
        case discardSuspended(id: Int)  // forget one task that waits; what is under way goes on
        case timer(TogetherTimer)
        case setMode(Mode)  // the app has checked what operate mode needs
        case refused(String)  // why it could not be granted
        case pause, resume, stop, end
        case escapeTwice
        case userInput  // a real key or mouse button, outside Freefall
        case front(TogetherApp?)  // another app came to the front
        case result(TogetherJob, TogetherOutcome)
        case confirm(generation: Int, id: Int, approved: Bool)
    }

    public enum Effect: Equatable, Sendable {
        case requestAccess(token: Int)  // answer with .authorized
        case openMic(token: Int)  // start (or restart) recognising; answer with .heard
        case closeMic
        case timer(TogetherTimer, after: Double)  // answer with .timer
        case run(TogetherJob)  // answer with .result
        case cancel(generation: Int)  // nothing older than this may act
        case askConfirm(Confirm)  // answer with .confirm
        case dismissConfirm
        case mode(Mode)
        case close
    }

    public private(set) var mode: Mode = .preview
    public private(set) var mic: Mic = .off
    public private(set) var generation = 0
    public private(set) var items: [Item] = []
    /// The recogniser's transcript of the current stretch of speech.
    public private(set) var heard = ""
    /// The last whole request.
    public private(set) var goal = ""
    public enum Hint: Equatable, Sendable {
        case explore
        case next(String)
        case edit(String)
        case checkScreen
    }
    public private(set) var hint: Hint?
    /// Only the tab request from the displayed sharing error, never its tail.
    public private(set) var tabRetry: String?
    public private(set) var status = Together.welcome {
        didSet {
            hint = nil
            tabRetry = nil
        }
    }
    public private(set) var confirm: Confirm?
    /// The app steps act in when they name none.
    public private(set) var context: TogetherApp?
    public private(set) var front: TogetherApp?
    public private(set) var micToken = 0
    public private(set) var ended = false
    /// The tasks set aside for one that goes first, oldest first. The last one comes back first.
    public private(set) var suspendedTasks: [SuspendedTask] = []

    var flight: TogetherJob?
    var consumed = ""
    var version = 0
    var askedAtVersion = 0
    var settled = false
    var draft: [Int] = []
    var draftClosed = false
    var skip: [TogetherStep] = []
    var lastBatch: [TogetherStep] = []
    var batch = 0
    var nextID = 1
    var found: Found?
    var carried: String?
    var activity = 0
    var emptyRuns = 0
    var objecting = false
    /// "不对" was said without a replacement; the next words alone are taken as one.
    package private(set) var awaitingCorrection = false
    /// The target that objection named ("不是今天"): the one the awaited words replace.
    var disputed: String?
    /// A correction reaches steps from this id on. A stop or a change of mode moves it past them all.
    var horizon = 0
    /// The task in hand. Steps are added to it, and only its steps can be corrected.
    var lane = 0
    var nextTaskID = 1
    /// The request in hand is going as it was asked. When all of it is done, the task under it
    /// comes back. Any stop ends that: the task then waits for "继续".
    var onCourse = false
    /// The app the task that just finished was working in, while the task under it comes back
    /// by itself. Word that it is in front may still be on its way: that is not the user
    /// leaving. Any stop, and "继续", ends it: after those nothing is expected late.
    var leaving: TogetherApp?

    static let askWhat = "先停下了。要换成什么？直接说新的目标就好。"
    static let askFirst = "要先做哪一件？说出要做的事，比如“插队 查找 明天”。"
    static let returnsItself = "这一件做完会自动回到上一件。"
    static let nothingWaits = "没有在等的事。可以直接说要做什么。"

    public init() {}

    public var phase: Phase {
        if ended { return .ended }
        if flight != nil { return .working }
        if confirm != nil { return .confirming }
        for item in items where item.state == .held { return .paused }
        // What went first stopped short of finishing. The tasks under it wait for "继续".
        if !suspendedTasks.isEmpty { return .paused }
        return .idle
    }

    /// There is a task in hand to set aside: under way, waiting for an answer, or paused.
    /// What is finished is not one, and neither is speech that is still being said.
    public var canInterpose: Bool {
        !ended && items.contains { !$0.draft && ($0.isOpen || $0.state == .held) }
    }

    /// Said when what went first stops short: the task under it only comes back when asked.
    var backNote: String {
        guard let task = suspendedTasks.last else { return "" }
        return "说“继续”回到上一件：\(task.label)。"
    }

    /// Said when asked to go back while what went first is still under way.
    var handsBack: String {
        guard let task = suspendedTasks.last, task.manual else { return Self.returnsItself }
        return "这一件还在进行。" + backNote
    }

    public var listening: Bool { mic == .listening }

    /// The part of the transcript that has not been acted on yet.
    public var hearing: String {
        Dictation.tidy(TogetherTranscript.pending(consumed: consumed, text: heard).pending)
    }

    private static func replyText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.!！")))
    }

    // MARK: - Events

    public mutating func handle(_ event: Event) -> [Effect] {
        guard !ended else { return [] }
        var out: [Effect] = []
        switch event {
        case .mic(let access):
            if mic != .off {
                closeMic(&out)
                status = "已停止收音。可以打字，或再点麦克风。"
            } else {
                switch access {
                case .blocked(let why):
                    status = why.text
                case .undetermined:
                    micToken += 1
                    mic = .authorizing
                    out.append(.requestAccess(token: micToken))
                case .granted:
                    openMic(&out)
                    status = "说“等一下”就能暂停，也可以直接改口。"
                }
            }
            touch(&out)
        case .authorized(let token, let access):
            guard token == micToken, mic == .authorizing else { break }
            mic = .off
            switch access {
            case .granted: status = "已授权。请再点一次麦克风开始说话。"
            case .undetermined: status = Dictation.Notice.notAuthorized.text
            case .blocked(let why): status = why.text
            }
        case .micFailed(let token, let why):
            guard token == micToken, mic == .listening else { break }
            closeMic(&out)
            status = why.text
        case .heard(let token, let text, let isFinal):
            guard token == micToken, mic == .listening else { break }
            if text != heard {
                heard = text
                version += 1
                settled = false
                if !Dictation.tidy(text).isEmpty { emptyRuns = 0 }
                if !isFinal {
                    out.append(.timer(.settled(version), after: Together.settleSeconds))
                    out.append(.timer(.quiet(version), after: Together.quietSeconds))
                }
                out.append(.timer(.micIdle(version), after: Together.micIdleSeconds))
            }
            listen(whole: isFinal, &out)
            if isFinal { recognitionEnded(&out) }
        case .speechEnded(let token):
            guard token == micToken, mic == .listening else { break }
            // Recognition failed; do not turn an unfinished answer into consent.
            reconcile([], closed: true, &out)
            recognitionEnded(&out)
        case .editing(let text):
            guard mic != .off || flight != nil || confirm != nil else { break }
            // Take the recognizer out of the race before handling a new draft.
            // In particular, a delayed final “确认” must not beat the keyboard.
            let hadMic = mic != .off
            closeMic(&out)
            let reply = Self.replyText(text)
            let answering = !reply.isEmpty && ("确认".hasPrefix(reply) || "取消".hasPrefix(reply))
            if flight != nil || (confirm != nil && !answering) {
                interrupt(hold: true, &out)
                status = "已暂停。点「插队」做完再回来，按回车改做新指令。"
            } else if hadMic, confirm == nil, !awaitingCorrection {
                status = "已停止收音。按回车提交，或再点麦克风。"
            }
        case .typed(let text):
            guard text.count <= Together.maxTyped else {
                status = "指令超过 \(Together.maxTyped) 字，请缩短后再试。"
                break
            }
            let line = text
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            absorb(line, speech: false, whole: true, &out)
            objecting = false
        case .interpose(let text):
            interpose(text, &out)
        case .discardSuspended(let id):
            discard(id)
        case .timer(let timer):
            fire(timer, &out)
        case .setMode(let wanted):
            guard wanted != mode else { break }
            changeMode(wanted, &out)
            status = wanted == .operate
                ? "已准备好。点击或输入前会先问你。"
                : "已回到预演：只查找和标出目标，不点击、不输入。"
            touch(&out)
        case .refused(let why):
            status = why
        case .pause:
            let any = interrupt(hold: true, &out)
            status = any ? "继续时会重新定位目标。" : "现在没有在执行的步骤。"
            touch(&out)
        case .resume:
            resume(&out)
            touch(&out)
        case .stop:
            stop(&out)
            touch(&out)
        case .end:
            end(&out)
        case .escapeTwice:
            stop(&out)
            if mode == .operate { changeMode(.preview, &out) }
            closeMic(&out)
            status = "已停止。"
        case .userInput:
            guard mode == .operate, flight != nil || confirm != nil else { break }
            interrupt(hold: true, &out)
            status = "你在操作，我先停下。说“继续”或点继续，会按新画面重新定位。"
        case .front(let app):
            let before = front
            front = app
            // Our own switch: its result follows.
            if let job = flight, job.stage == .commit, job.step.isSwitch { break }
            if mode == .operate, flight != nil || confirm != nil {
                var acting = flight?.app
                if acting == nil, let c = confirm, let i = index(c.id) { acting = items[i].app }
                if let acting, let app, acting.pid != app.pid {
                    // The first job of a task that came back: the runner brings its app forward and
                    // checks it. Until that app has been in front, the one the finished task left
                    // may still be reported, late. Any other app is the user going somewhere else.
                    if let job = flight, job.resumeID != nil, before?.pid != acting.pid, app.pid == leaving?.pid { break }
                    interrupt(hold: true, &out)
                    status = "前台应用变了，已暂停。说“继续”会回到「\(acting.name)」重新定位。"
                }
                break
            }
            if flight == nil, confirm == nil, let app, app != context {
                // Said late about the app a finished task left, and known already: the task that
                // came back and waits for the user keeps its own app and its own "它".
                if app.pid == leaving?.pid, app.pid == before?.pid { break }
                context = app
                found = nil
                if case .next = hint { hint = nil }
            }
        case .result(let job, let outcome):
            guard flight == job else {
                // Cut off, yet it had already happened: say so, and do not do it again on "继续".
                // Only for the step as it was: one corrected since then, or moved to another
                // app, is another request, and what the old one did there is not this one.
                if job.stage == .commit, let i = index(job.id), items[i].state == .held || items[i].state == .dropped,
                   items[i].commitGeneration == job.generation, items[i].resolved == job.step, items[i].app == job.app {
                    switch outcome {
                    case .done:
                        items[i].state = .done
                        items[i].note = "打断前已完成"
                    case .app(let app):
                        items[i].state = .done
                        items[i].note = "打断前已切到「\(app.name)」"
                        arrive(app)
                    default:
                        break
                    }
                } else if job.stage == .commit {
                    // The same for a step of a task that was set aside.
                    acknowledge(job, outcome)
                }
                break
            }
            flight = nil
            touch(&out)
            if let i = index(job.id) { settle(i, job, outcome) }
            advance(&out)
        case .confirm(let g, let id, let approved):
            guard let c = confirm, c.generation == g, c.id == id, g == generation else { break }
            answer(c, approved: approved, note: "已取消。", &out)
            touch(&out)
        }
        return out
    }

    mutating func fire(_ timer: TogetherTimer, _ out: inout [Effect]) {
        switch timer {
        case .settled(let v):
            guard v == version, mic == .listening else { return }
            settled = true
            // A stable partial may start looking. It is never consent.
            advance(&out)
        case .quiet(let v):
            guard v == version, mic == .listening else { return }
            listen(whole: true, &out)
            // A long transcript starts over while nobody is speaking (and no verb is waiting for its words).
            if !ended, mic == .listening, consumed.count >= Together.restartLength, consumed.count == heard.count {
                heard = ""
                consumed = ""
                micToken += 1
                out.append(.openMic(token: micToken))
            }
        case .micIdle(let v):
            guard v == version, mic == .listening else { return }
            closeMic(&out)
            status = "一段时间没有听到声音，已停止收音。点麦克风可继续。"
        case .restartMic(let token):
            guard token == micToken, mic == .listening else { return }
            out.append(.openMic(token: token))
        case .confirm(let g, let id):
            guard let c = confirm, c.generation == g, c.id == id else { return }
            answer(c, approved: false, note: "没有确认，已取消。", &out)
        case .operateIdle(let n):
            guard n == activity, mode == .operate, flight == nil, confirm == nil else { return }
            closeMic(&out)
            changeMode(.preview, &out)
            status = "已暂停收音。再点麦克风或输入指令即可继续。"
        }
    }

    // MARK: - Microphone

    mutating func openMic(_ out: inout [Effect]) {
        micToken += 1
        mic = .listening
        heard = ""
        consumed = ""
        skip = []
        settled = false
        emptyRuns = 0
        version += 1
        out.append(.openMic(token: micToken))
        out.append(.timer(.micIdle(version), after: Together.micIdleSeconds))
    }

    /// Turning the mic off does not commit a partial transcript.
    mutating func closeMic(_ out: inout [Effect]) {
        let was = mic
        guard was != .off else { return }
        micToken += 1  // late callbacks and permission answers change nothing
        mic = .off
        if was == .listening {
            reconcile([], closed: true, &out)
            out.append(.closeMic)
        }
        heard = ""
        consumed = ""
        settled = false
    }

    /// The recogniser stopped by itself. Keep listening without another press.
    mutating func recognitionEnded(_ out: inout [Effect]) {
        guard !ended, mic == .listening else { return }
        let empty = Dictation.tidy(heard).isEmpty
        heard = ""
        consumed = ""
        settled = false
        micToken += 1
        guard empty else {
            out.append(.openMic(token: micToken))
            return
        }
        emptyRuns += 1
        if emptyRuns > Together.maxEmptyRuns {
            mic = .off
            out.append(.closeMic)
            status = "没有听到声音，已停止收音。点麦克风可继续。"
        } else {
            out.append(.timer(.restartMic(micToken), after: 0.4))
        }
    }

    // MARK: - Words

    mutating func listen(whole: Bool, _ out: inout [Effect]) {
        let aligned = TogetherTranscript.pending(consumed: consumed, text: heard)
        if aligned.fresh {
            // A new transcript may repeat the request that was just carried out.
            consumed = ""
            skip = lastBatch
        }
        let waiting = absorb(aligned.pending, speech: true, whole: whole, &out)
        if whole, !ended {
            // A verb said just before a breath stays with the words that follow it.
            consumed = String(heard.dropLast(waiting))
            objecting = false
            skip = []
        }
    }

    /// Words that act the moment they are heard. A change of mind stops
    /// things at once and is carried out when the sentence is whole.
    static func cuts(_ phrase: TogetherPhrase, whole: Bool) -> Bool {
        switch phrase {
        case .pause, .cancel, .stop: return true
        case .end, .resume: return whole
        case .objection, .correct: return !whole
        default: return false
        }
    }

    /// Returns how many characters at the end of `input` are a verb still waiting for its words.
    @discardableResult
    mutating func absorb(_ input: String, speech: Bool, whole: Bool, _ out: inout [Effect]) -> Int {
        if TogetherGuide.isQuestion(input) {
            if speech && !draft.isEmpty { reconcile([], closed: true, &out) }
            if whole {
                if flight != nil || confirm != nil || items.contains(where: { $0.isOpen }) {
                    interrupt(hold: true, &out)
                }
                awaitingCorrection = false
                disputed = nil
                status = TogetherGuide.answer
                hint = .explore
                touch(&out)
            }
            return 0
        }
        var text = input
        for _ in 0..<12 {
            // "插队 查找明天": the first word puts the rest before the task in hand. It is not part of it.
            let sentence = text
            var outright = false
            var first = false
            if let lead = TogetherParser.goesFirst(text) {
                outright = lead.explicit
                first = !lead.explicit
                text = String(text.dropFirst(lead.length))
            }
            let scanned = TogetherParser.scan(text, voice: speech)
            let clauses = scanned.clauses
            var cut: Int?
            for (k, clause) in clauses.enumerated() where Self.cuts(clause.phrase, whole: whole) {
                cut = k
                break
            }
            let steps = Self.leadingSteps(Array(clauses[..<(cut ?? clauses.count)]))
            // Asked to go first: outright, with "做完再回来", or with "先" before what is not a list of its own.
            let ahead = outright || scanned.back || (first && !TogetherParser.listed(text, clauses))
            guard let k = cut else {
                if !whole {
                    if ahead, canInterpose, outright || !steps.isEmpty {
                        // Heard early: what is in hand stops now. Nothing is set aside and nothing
                        // of the request starts until it is whole.
                        reconcile([], closed: true, &out)
                        if !objecting {
                            objecting = true
                            interrupt(hold: true, &out)
                            status = "听到要先做别的，先停一下。"
                        }
                        consumed = String(heard.dropLast(sentence.count))
                        return 0
                    }
                    glimpse(clauses, &out)
                } else if outright, steps.isEmpty {
                    // "插队" with no request puts nothing first, and a "确认" after it approves nothing.
                    // Said alone before a breath, it stays with the words that follow it.
                    if speech { reconcile([], closed: true, &out) }
                    status = Self.askFirst
                    return speech && clauses.isEmpty ? sentence.count : 0
                } else if clauses.isEmpty, scanned.back {
                    // "回到刚才的任务" with nothing to do first: say how, and start nothing.
                    if speech { reconcile([], closed: true, &out) }
                    if suspendedTasks.isEmpty {
                        status = Self.nothingWaits
                    } else {
                        status = phase == .paused ? backNote : handsBack
                    }
                    return 0
                } else {
                    if ahead, !steps.isEmpty {
                        // A verb still waits for its words: the request is not whole yet.
                        if speech, scanned.dangling != nil, canInterpose { return sentence.count }
                        guard makeRoom(steps, speech: speech, &out) else { return 0 }
                    }
                    commit(clauses, said: text, speech: speech, run: true, &out)
                }
                if let from = scanned.dangling { return text.count - from }
                return 0
            }
            // What came before the word is a request of its own; it does not start.
            let before = Array(clauses[..<k])
            var room = true
            if ahead, !steps.isEmpty { room = makeRoom(steps, speech: speech, &out) }
            if !before.isEmpty, room {
                commit(before, said: String(text.prefix(clauses[k].start)), speech: speech, run: false, &out)
            } else if speech {
                reconcile([], closed: true, &out)
            }
            let next = k + 1 < clauses.count ? clauses[k + 1].start : text.count
            switch clauses[k].phrase {
            case .objection, .correct:
                if !objecting {
                    objecting = true
                    interrupt(hold: true, &out)
                    status = "听到改口，先停一下。"
                }
                if speech { consumed = String(heard.dropLast(text.count - clauses[k].start)) }
                return 0
            case .pause:
                let any = interrupt(hold: true, &out)
                status = any ? "说“继续”后，我会重新定位目标。" : "好，我等你。"
            case .cancel:
                interrupt(hold: false, &out)
                stoppedShort()
                awaitingCorrection = false
                disputed = nil
                status = "已取消。" + backNote
            case .stop:
                stop(&out)
            case .end:
                end(&out)
                return 0
            case .resume:
                resume(&out)
            default:
                break
            }
            if speech { consumed = String(heard.dropLast(text.count - next)) }
            text = String(text.dropFirst(next))
            if text.isEmpty { return 0 }
        }
        return 0
    }

    static func leadingSteps(_ clauses: [TogetherClause]) -> [TogetherStep] {
        var steps: [TogetherStep] = []
        for clause in clauses {
            guard case .step(let step) = clause.phrase else { break }
            steps.append(step)
        }
        return steps
    }

    /// Steps a new transcript repeats from the request before it are not done twice.
    func unrepeated(_ steps: [TogetherStep]) -> [TogetherStep] {
        var i = 0
        while i < steps.count, i < skip.count, steps[i] == skip[i] { i += 1 }
        return Array(steps.dropFirst(i))
    }

    /// Unfinished speech: keep the draft steps in line with it and start what can be taken back.
    mutating func glimpse(_ clauses: [TogetherClause], _ out: inout [Effect]) {
        let steps = Self.leadingSteps(clauses)
        reconcile(unrepeated(steps), closed: clauses.count > steps.count, &out)
        advance(&out)
    }

    /// The draft steps follow the transcript: what still reads the same stays
    /// (with what it has found), the rest is replaced.
    mutating func reconcile(_ steps: [TogetherStep], closed: Bool, _ out: inout [Effect]) {
        var keep = 0
        while keep < draft.count, keep < steps.count, let i = index(draft[keep]), items[i].step == steps[keep] { keep += 1 }
        if keep < draft.count {
            let gone = Set(draft[keep...])
            if let job = flight, gone.contains(job.id) {
                // Its result no longer has a step. Forgetting the job is not enough: it could
                // still read, mark or bring forward the old target, so its generation ends here.
                flight = nil
                generation += 1
                out.append(.cancel(generation: generation))
            }
            for item in items where gone.contains(item.id) {
                if case .find = item.step { found = nil }  // "它" was a word that has since changed
            }
            items.removeAll { gone.contains($0.id) }
            draft.removeLast(draft.count - keep)
        }
        for step in steps.dropFirst(keep) { draft.append(add(step, draft: true)) }
        draftClosed = closed
    }

    /// A whole request: typed, or speech that ended or went quiet.
    mutating func commit(_ clauses: [TogetherClause], said: String, speech: Bool, run: Bool, _ out: inout [Effect]) {
        let lead = Self.leadingSteps(clauses)
        let afterObjection = awaitingCorrection
        var objected = false
        var named = disputed
        var planned: [TogetherStep] = []
        batch += 1
        if speech {
            planned = unrepeated(lead)
            reconcile(planned, closed: true, &out)
            if !draft.isEmpty { supersede() }
            for id in draft {
                guard let i = index(id) else { continue }
                items[i].draft = false
                items[i].batch = batch
            }
            draft = []
        } else {
            planned = lead
            if !planned.isEmpty { supersede() }
            for step in planned { add(step, draft: false) }
        }
        var understood = !planned.isEmpty
        var unknown: [String] = []
        for clause in clauses.dropFirst(lead.count) {
            switch clause.phrase {
            case .step(let step):
                if planned.isEmpty { supersede() }
                add(step, draft: false)
                planned.append(step)
                understood = true
                objected = false
            case .correct(let from, let to):
                // "不是今天", a breath, "改成明天": it is still 今天 that is replaced.
                correct(from: from ?? (afterObjection ? disputed : nil), to: to, &out)
                understood = true
                objected = false
            case .objection:
                // Nothing is guessed: what was asked for waits until a new target is said.
                interrupt(hold: true, &out)
                status = Self.askWhat
                understood = true
                objected = true
                named = clause.disputed
            case .approve:
                // A complete, separate “确认”, heard after this prompt. Never
                // the prefix of “确认一下…” or a clause before “等一下”.
                let reply = Self.replyText(said)
                if run, clauses.count == 1, reply == "确认", let c = confirm, !speech || version > askedAtVersion {
                    answer(c, approved: true, note: "", &out)
                }
                understood = true
            case .unknown(let text):
                unknown.append(text)
            default:
                break
            }
        }
        if !planned.isEmpty {
            goal = Dictation.tidy(said)
            lastBatch = planned
            onCourse = true
        } else if !understood, let first = unknown.first {
            // "不对", a breath, and then only the word that was meant.
            let value = afterObjection ? TogetherParser.replacement(first, voice: speech) : ""
            if !value.isEmpty {
                correct(from: disputed, to: value, &out)
            } else if afterObjection {
                status = Self.askWhat
                objected = true
            } else {
                status = "没听懂「\(Together.short(first))」。试试下面的例子，把目标换成你的。"
                hint = .explore
            }
        }
        if !clauses.isEmpty {
            awaitingCorrection = objected
            disputed = objected ? named : nil
        }
        // A step that already failed while it was being said stops what follows it.
        for i in items.indices where items[i].batch == batch && items[i].state == .failed {
            dropAfter(i, "上一步没成功，未执行", stranded: true)
            stoppedShort()
            break
        }
        trim()
        if run {
            touch(&out)
            advance(&out)
        }
    }

    /// A new request replaces what was paused, and what waited for a failed step before it.
    mutating func supersede() {
        for i in items.indices {
            if !draft.contains(items[i].id) { items[i].stranded = false }
            guard items[i].state == .held else { continue }
            items[i].state = .dropped
            items[i].note = "已被新的指令取代"
        }
    }

    @discardableResult
    mutating func add(_ step: TogetherStep, draft: Bool) -> Int {
        var item = Item(id: nextID, step: step, batch: batch, draft: draft)
        item.lane = lane
        nextID += 1
        if !step.isSwitch {
            // After an app switch that is still under way, the app is the one it leads to.
            var pending: Item?
            for other in items where other.isOpen && other.step.isSwitch { pending = other }
            item.app = pending != nil ? pending?.app : context
        }
        items.append(item)
        return item.id
    }

    static func isLookup(_ step: TogetherStep) -> Bool {
        if case .find = step { return true }
        return false
    }

    /// Use the same target for suggestions and execution. Never fall back
    /// to a different step if the user named a target that isn't there.
    package var correctionTarget: TogetherStep? {
        guard awaitingCorrection, let i = correctionIndex(disputed) else { return nil }
        return items[i].step
    }

    private func correctionIndex(_ name: String?) -> Int? {
        // Only the task in hand: one that went first, or one that waits, is out of reach.
        let reach = items.indices.filter { items[$0].lane == lane && items[$0].id >= horizon && items[$0].step.argument != nil }
        let wanted = TogetherApps.key(name ?? "")
        if !wanted.isEmpty {
            let live = reach.filter { items[$0].state != .dropped }
            return live.last(where: { TogetherApps.key(items[$0].step.argument ?? "") == wanted })
                ?? live.last(where: { TogetherApps.key(items[$0].step.argument ?? "").contains(wanted) })
        }
        // Skip downstream steps lost to an earlier failure, not explicit cancellations.
        guard let last = reach.last(where: { !items[$0].stranded }), items[last].state != .dropped else { return nil }
        return last
    }

    /// Replace the named step in its original app. Held steps still need
    /// their own approvals. Only adjacent lookups may follow a repaired
    /// failure: a dropped action must be requested again.
    mutating func correct(from: String?, to: String, _ out: inout [Effect]) {
        guard let t = correctionIndex(from) else {
            if let from, !TogetherApps.key(from).isEmpty {
                interrupt(hold: true, &out)
                status = "没有找到「\(Together.short(from))」这一步，什么都没改。说“继续”照原来的做，或直接说要做什么。"
            } else {
                status = "没有可以改的上一步。可以直接说要做什么。"
            }
            return
        }
        interrupt(hold: true, &out)
        let old = items[t]
        let argument = old.step.argument ?? ""
        var value = to
        if let from, !from.isEmpty, argument != from, argument.contains(from) {
            value = argument.replacingOccurrences(of: from, with: to)
        }
        let step = old.step.replacing(value)
        // "它" was the word that has just been taken back.
        if case .find(let text) = old.step, found?.text == text { found = nil }
        if old.state == .done {
            // It has happened. The corrected one comes after it, and what was said after it
            // and has not happened yet follows the corrected one, not the old one.
            let later = items[(t + 1)...].filter { $0.batch == old.batch }.map { $0.id }
            let first = add(step, draft: false)
            if !step.isSwitch, let i = index(first) {
                items[i].app = old.app
                // The task came back and has not said so yet. The corrected look now goes before
                // the step of the same request that was to say it, in the same app: it says it
                // first. A new request, or a step of any other request, never takes that over.
                items[i].resumeID = items.first(where: {
                    $0.batch == old.batch && $0.app == old.app && $0.state == .held && $0.resumeID != nil
                })?.resumeID
            }
            // Up to the next switch the steps were said for the app that is corrected.
            var there = step.isSwitch
            // Replay lookups only up to the first action in the original app.
            var clear = true
            for id in later {
                guard let j = index(id) else { continue }
                var item = items[j]
                if item.step.isSwitch { there = false }
                let look = there && clear && Self.isLookup(item.step)
                if item.state == .held || (look && item.stranded) {
                    // It was waiting: it goes on in its turn, and is asked about again.
                    items.remove(at: j)
                    item.state = .queued
                    item.note = ""
                    item.stranded = false
                    item.batch = batch
                    if there {
                        item.app = nil
                        item.resolved = nil
                        item.commitGeneration = nil
                    }
                    items.append(item)
                } else if look, item.state == .done || item.state == .failed {
                    // In the other app, what only looked is looked for again.
                    add(item.step, draft: false)
                } else {
                    // What was done is not done twice, what was cancelled stays cancelled,
                    // and nothing said after it is picked up on its own.
                    clear = false
                }
            }
        } else {
            items[t].step = step
            items[t].state = .queued
            items[t].note = ""
            items[t].resolved = nil
            items[t].commitGeneration = nil
            if step.isSwitch { items[t].app = nil }
            var sameApp = step.isSwitch
            var restoreLookups = old.state == .failed
            var j = t + 1
            while j < items.count, items[j].batch == old.batch {
                if items[j].step.isSwitch { sameApp = false }
                restoreLookups = restoreLookups && items[j].stranded && Self.isLookup(items[j].step)
                if items[j].state == .held || restoreLookups {
                    items[j].state = .queued
                    items[j].note = ""
                    items[j].stranded = false
                    if sameApp { items[j].app = nil }
                }
                j += 1
            }
        }
        // Another request that was paused still waits for "继续".
        for i in items.indices where items[i].state == .held && items[i].batch == old.batch {
            items[i].state = .queued
            items[i].note = ""
        }
        onCourse = true
        status = "改成\(step.words)。"
    }

    // MARK: - Going first

    /// "先做这一件", asked for outright. Only a whole request made of steps is taken: an empty
    /// line, a control word, a lone "确认" or a verb without its words changes nothing, and the
    /// task in hand goes on as it was. With nothing in hand it is an ordinary request.
    mutating func interpose(_ line: String, _ out: inout [Effect]) {
        guard line.count <= Together.maxTyped else {
            status = "指令超过 \(Together.maxTyped) 字，请缩短后再试。"
            return
        }
        var text = line
        if let lead = TogetherParser.goesFirst(text), lead.explicit { text = String(text.dropFirst(lead.length)) }
        let scanned = TogetherParser.scan(text, voice: false)
        let steps = Self.leadingSteps(scanned.clauses)
        guard !steps.isEmpty, steps.count == scanned.clauses.count, scanned.dangling == nil else {
            status = Self.askFirst
            return
        }
        guard makeRoom(steps, speech: false, &out) else { return }
        commit(scanned.clauses, said: text, speech: false, run: true, &out)
        objecting = false
    }

    /// Set the task in hand aside for a request that goes first. With nothing in hand the request
    /// is an ordinary one. False when no more tasks can wait: the request is then not taken at
    /// all, and no task that waits is pushed out for it.
    mutating func makeRoom(_ steps: [TogetherStep], speech: Bool, _ out: inout [Effect]) -> Bool {
        // A transcript that says the last request again asks for nothing new.
        if speech, unrepeated(steps).isEmpty { return true }
        guard canInterpose else { return true }
        // What was heard on the way is this request, not part of the task in hand.
        if !draft.isEmpty { reconcile([], closed: true, &out) }
        guard suspendedTasks.count < Self.maxSuspended else {
            status = "已有 \(Self.maxSuspended) 件待续。先完成当前任务，或点 × 移除一件。"
            return false
        }
        suspend(&out)
        return true
    }

    /// The task in hand waits. Its generation ends here, with its jobs, its question and their
    /// timers. Its unfinished steps leave the list, so nothing said later can touch them, and
    /// what its words meant ("它", the app, the text it carries) goes with them.
    mutating func suspend(_ out: inout [Effect]) {
        interrupt(hold: true, &out)
        let left = items.filter { $0.state == .held }
        items.removeAll { $0.state == .held }
        suspendedTasks.append(SuspendedTask(
            id: nextTaskID, label: left.first.map { SuspendedTask.label($0.step) } ?? "", app: left.first?.app ?? context,
            items: left, lane: lane, goal: goal, context: context, found: found, carried: carried, horizon: horizon,
            awaitingCorrection: awaitingCorrection, disputed: disputed))
        // What goes first starts from the app in front and nothing else.
        lane = nextTaskID
        nextTaskID += 1
        goal = ""
        found = nil
        carried = nil
        horizon = nextID
        awaitingCorrection = false
        disputed = nil
    }

    /// The task set aside last is in hand again, and every generation before this ends. Its
    /// steps start over from looking, and a click or text is asked about again. It does not go
    /// on by itself when a step that changes something was cut off without saying whether it
    /// happened, or when it was waiting for a new target: then it stays paused.
    mutating func restore(_ out: inout [Effect]) {
        guard let task = suspendedTasks.popLast() else { return }
        if !draft.isEmpty { reconcile([], closed: true, &out) }
        generation += 1
        out.append(.cancel(generation: generation))
        consumed = heard
        lane = task.lane
        goal = task.goal
        context = task.context
        found = task.found
        carried = task.carried
        horizon = task.horizon
        awaitingCorrection = task.awaitingCorrection
        disputed = task.disputed
        let left = task.items.contains { $0.state == .held }
        let go = left && !task.unsure && !task.awaitingCorrection
        for var item in task.items {
            if item.state == .held {
                item.resumeID = task.id
                if go {
                    item.state = .queued
                    item.note = ""
                }
            }
            items.append(item)
        }
        trim()
        if !left {
            status = "上一件已经做完：\(task.label)。"
        } else if go {
            status = "回到上一件：\(task.label)。"
        } else if task.awaitingCorrection {
            status = "回到上一件：\(task.label)。" + Self.askWhat
        } else {
            status = "回到上一件：\(task.label)。上一步可能已经执行，请核对后说“继续”。"
        }
        onCourse = go || !left
        advance(&out)
    }

    /// Forget one task that waits. Nothing starts, stops or comes back for it, and what is under
    /// way does not notice. Only what was said about going back is put right: it names the task
    /// that is next now, or no task at all. Why a step failed stays as it was said.
    mutating func discard(_ id: Int) {
        let said = backNote
        let asked = suspendedTasks.last.map { $0.id == id && $0.manual } ?? false
        suspendedTasks.removeAll { $0.id == id }
        // What went first had stopped short: the task that is next now must be asked for too.
        if asked, !suspendedTasks.isEmpty { suspendedTasks[suspendedTasks.count - 1].manual = true }
        let next = backNote
        guard next != said else { return }
        var text: String
        if status.hasSuffix(said) {
            text = String(status.dropLast(said.count)) + next
        } else if next.isEmpty, status == Self.returnsItself {
            text = ""
        } else {
            return
        }
        if text.isEmpty { text = Self.nothingWaits }
        // What the failure offered to do about it stays too.
        let offered = hint
        let retry = tabRetry
        status = text
        hint = offered
        tabRetry = retry
    }

    /// What went first has stopped short of finishing: it failed, was declined, was not answered
    /// or was given up. The task under it now comes back only when asked. Nothing asked for and
    /// done after this, in this task or in one set aside above it, opens that again.
    mutating func stoppedShort() {
        guard !suspendedTasks.isEmpty else { return }
        suspendedTasks[suspendedTasks.count - 1].manual = true
    }

    /// A request is done, and the task under it must be asked for: what was just said stays,
    /// with how to go back.
    mutating func offerBack() {
        let note = backNote
        guard !note.isEmpty, !status.hasSuffix(note) else { return }
        var text = status
        if let last = text.last, !"。！？.!?…".contains(last) { text += "。" }
        let offered = hint
        let retry = tabRetry
        status = text + note
        hint = offered
        tabRetry = retry
    }

    /// The last request of the task in hand is done, all of it: nothing waits, failed or was given up.
    var finishedWell: Bool {
        guard let last = items.last(where: { $0.lane == lane }) else { return false }
        return !items.contains { $0.lane == lane && ($0.isOpen || $0.state == .held || ($0.batch == last.batch && $0.state != .done)) }
    }

    /// A step of a task that waits was cut off, yet it had already happened: it is not done
    /// again when the task comes back. Only for the step as it was, like one in the list.
    mutating func acknowledge(_ job: TogetherJob, _ outcome: TogetherOutcome) {
        for t in suspendedTasks.indices {
            guard let i = suspendedTasks[t].items.firstIndex(where: { $0.id == job.id }) else { continue }
            let item = suspendedTasks[t].items[i]
            guard item.state == .held, item.commitGeneration == job.generation, item.resolved == job.step, item.app == job.app else { return }
            switch outcome {
            case .done:
                suspendedTasks[t].items[i].state = .done
                suspendedTasks[t].items[i].note = "打断前已完成"
            case .app(let app):
                suspendedTasks[t].items[i].state = .done
                suspendedTasks[t].items[i].note = "打断前已切到「\(app.name)」"
                // Its own steps act there when it comes back. The task in hand is not moved.
                suspendedTasks[t].context = app
                suspendedTasks[t].found = nil
            default:
                break
            }
            return
        }
    }

    // MARK: - Stopping

    /// End the current generation: nothing issued before may act. Steps that
    /// have not happened are kept for "继续" (`hold`) or given up.
    @discardableResult
    mutating func interrupt(hold: Bool, _ out: inout [Effect]) -> Bool {
        generation += 1
        flight = nil
        onCourse = false
        leaving = nil
        if confirm != nil {
            confirm = nil
            out.append(.dismissConfirm)
        }
        out.append(.cancel(generation: generation))
        var any = false
        for i in items.indices {
            if !hold { items[i].stranded = false }  // given up: no correction brings it back
            if items[i].isOpen {
                items[i].state = hold ? .held : .dropped
                items[i].note = hold ? "已暂停" : "已取消"
                items[i].draft = false
                any = true
            } else if !hold, items[i].state == .held {
                items[i].state = .dropped
                items[i].note = "已取消"
            }
        }
        draft = []
        consumed = heard
        return any
    }

    mutating func resume(_ out: inout [Effect]) {
        // "继续" is the answer to "要换成什么": go on as asked. A later word is not a new target.
        awaitingCorrection = false
        disputed = nil
        leaving = nil
        var any = false
        for i in items.indices where items[i].state == .held {
            items[i].state = .queued
            items[i].note = ""
            any = true
        }
        if any {
            onCourse = true
            status = "继续。按现在的画面重新定位。"
            advance(&out)
        } else if suspendedTasks.isEmpty {
            status = "没有暂停的步骤。可以直接说要做什么。"
        } else if flight != nil || confirm != nil || items.contains(where: { $0.isOpen }) {
            status = handsBack
        } else {
            // What went first is over, one way or another: back to the task under it.
            restore(&out)
        }
    }

    mutating func stop(_ out: inout [Effect]) {
        interrupt(hold: false, &out)
        suspendedTasks = []
        found = nil
        carried = nil
        objecting = false
        awaitingCorrection = false
        disputed = nil
        horizon = nextID
        status = "已停止。"
    }

    mutating func end(_ out: inout [Effect]) {
        interrupt(hold: false, &out)
        if mic == .listening { out.append(.closeMic) }
        micToken += 1
        mic = .off
        if mode == .operate {
            mode = .preview
            out.append(.mode(.preview))
        }
        suspendedTasks = []
        found = nil
        carried = nil
        heard = ""
        consumed = ""
        ended = true
        status = "会话已结束。"
        out.append(.close)
    }

    /// Nothing asked for under the old mode may run under the new one, and no task waits across it.
    mutating func changeMode(_ wanted: Mode, _ out: inout [Effect]) {
        interrupt(hold: false, &out)
        suspendedTasks = []
        mode = wanted
        found = nil
        awaitingCorrection = false
        disputed = nil
        horizon = nextID
        out.append(.mode(wanted))
    }

    mutating func touch(_ out: inout [Effect]) {
        activity += 1
        if mode == .operate { out.append(.timer(.operateIdle(activity), after: Together.operateIdleSeconds)) }
    }

    // MARK: - Steps

    func index(_ id: Int) -> Int? { items.firstIndex { $0.id == id } }

    /// Start the next step when nothing is under way. One at a time, in order.
    mutating func advance(_ out: inout [Effect]) {
        guard !ended, flight == nil, confirm == nil else { return }
        var blocked = false
        var i = 0
        while i < items.count {
            let item = items[i]
            if item.draft, item.state == .failed || item.state == .dropped { blocked = true }
            guard item.state == .queued || item.state == .ready else {
                i += 1
                continue
            }
            if item.draft, blocked || !early(item) {
                blocked = true
                i += 1
                continue
            }
            if begin(i, &out) { return }
            i += 1
        }
        // Nothing is left to start. What went first and is done gives way to the task under it,
        // unless that one must be asked for: then it is only said how.
        if onCourse, draft.isEmpty, let under = suspendedTasks.last, finishedWell {
            if under.manual {
                offerBack()
            } else {
                // Its last step may have brought an app forward that is only now reported in front.
                leaving = items.last(where: { $0.lane == lane })?.app
                restore(&out)
            }
        }
    }

    /// What unfinished speech may start: finding the app, finding the
    /// target, and going to an app that was named. The last clause may still
    /// be growing, so it waits until it has stood for a moment.
    func early(_ item: Item) -> Bool {
        if item.state == .ready { return item.step.isSwitch }
        if draft.last == item.id, !draftClosed, !settled { return false }
        switch item.step {
        case .switchApp, .find, .click, .clickIt: return true
        default: return false
        }
    }

    /// True when the step is now under way or waiting for an answer.
    mutating func begin(_ i: Int, _ out: inout [Effect]) -> Bool {
        var step = items[i].step
        switch step {
        case .clickIt:
            guard let seen = found else {
                fail(i, "还没有定位到目标。先说「查找 …」，再说“点它”。")
                return false
            }
            step = .click(seen.text)
            items[i].app = seen.app
        case .typeCarried:
            guard let text = carried, !text.isEmpty else {
                fail(i, "还没有读到选中的文字。")
                return false
            }
            step = .type(text)
        default:
            break
        }
        if case .click(let label) = step, TogetherSafety.sensitive(label) {
            fail(i, TogetherSafety.refusal)
            return false
        }
        if case .type(let text) = step, text.isEmpty || text.count > CommandParser.maxTypeChars ||
            text.rangeOfCharacter(from: .controlCharacters) != nil {
            fail(i, "只支持单行文字，最多 \(CommandParser.maxTypeChars) 字。请缩短或移除换行后再试。")
            return false
        }
        items[i].resolved = step
        if items[i].state == .queued {
            if case .browserTab = step {
                // The app may be brought forward while the user speaks, but
                // never select a tab from a still-changing title.
                if mode == .preview {
                    finish(i, "预演：会" + step.words + "，没有切换。")
                    return false
                }
                found = nil
                launch(i, step, .commit, &out)
                return true
            }
            if case .scroll = step {
                if mode == .preview {
                    finish(i, "预演：会\(step.words)，没有滚动。")
                    return false
                }
                launch(i, step, .commit, &out)
            } else {
                launch(i, step, .probe, &out)
            }
            return true
        }
        // Found. What changes something comes next.
        switch step {
        case .switchApp:
            if mode == .operate {
                launch(i, step, .commit, &out)
                return true
            }
            arrive(items[i].app)
            finish(i, "预演：会切到「\(items[i].app?.name ?? "")」，没有切换。")
            return false
        case .click, .type:
            if mode == .preview {
                finish(i, "预演：会\(items[i].step.words)，没有执行。")
                return false
            }
            ask(i, step, &out)
            return true
        default:
            finish(i, items[i].note)
            return false
        }
    }

    mutating func launch(_ i: Int, _ step: TogetherStep, _ stage: TogetherJob.Stage, _ out: inout [Effect]) {
        if items[i].app == nil, !step.isSwitch { items[i].app = context }
        var job = TogetherJob(generation: generation, id: items[i].id, step: step, stage: stage, app: items[i].app)
        if let task = items[i].resumeID {
            // The first job of a task that came back says which one. The jobs after it need not.
            job.resumeID = task
            for j in items.indices where items[j].resumeID == task { items[j].resumeID = nil }
        }
        items[i].state = stage == .probe ? .probing : .running
        items[i].note = ""
        if stage == .commit { items[i].commitGeneration = generation }
        flight = job
        status = "正在\(items[i].step.words)…"
        out.append(.run(job))
    }

    mutating func ask(_ i: Int, _ step: TogetherStep, _ out: inout [Effect]) {
        let place = items[i].app.map { "在「\($0.name)」" } ?? ""
        let action: String
        switch step {
        case .type(let value): action = "输入“\(value)”"
        case .click(let value): action = "点击「\(value)」"
        default: action = step.words
        }
        let request = Confirm(generation: generation, id: items[i].id, summary: place + action)
        askedAtVersion = version
        items[i].state = .confirming
        confirm = request
        status = request.summary + "？说“确认”或点确认，说“取消”放弃。"
        out.append(.askConfirm(request))
        out.append(.timer(.confirm(generation: generation, id: request.id), after: Together.confirmSeconds))
    }

    mutating func answer(_ request: Confirm, approved: Bool, note: String, _ out: inout [Effect]) {
        confirm = nil
        out.append(.dismissConfirm)
        guard let i = index(request.id), items[i].state == .confirming else {
            advance(&out)
            return
        }
        if approved, let step = items[i].resolved {
            launch(i, step, .commit, &out)
        } else {
            items[i].state = .dropped
            items[i].note = "已取消"
            dropAfter(i, "已取消")
            stoppedShort()
            status = note + backNote
        }
    }

    mutating func settle(_ i: Int, _ job: TogetherJob, _ outcome: TogetherOutcome) {
        switch (job.stage, outcome) {
        case (_, .failed(let why, let recovery)):
            fail(i, why)
            switch recovery {
            case .refineTitle:
                if let request = tabRequest(at: i) { hint = .edit(request) }
            case .checkScreen:
                hint = .checkScreen
                tabRetry = tabRequest(at: i)
            case nil: break
            }
        case (.probe, .app(let app)):
            items[i].app = app
            items[i].state = .ready
            items[i].note = "找到应用「\(app.name)」"
            // The steps that follow it act in that app.
            var j = i + 1
            while j < items.count, !items[j].step.isSwitch {
                if items[j].isOpen, items[j].app == nil { items[j].app = app }
                j += 1
            }
        case (.probe, .found(let what)):
            if case .find(let text) = items[i].step {
                found = Found(text: text, app: items[i].app)
                finish(i, "找到\(what)")
            } else {
                items[i].state = .ready
                items[i].note = "找到\(what)"
            }
        case (.probe, .selection(let text)):
            carried = text
            finish(i, "已读取选中的 \(text.count) 个字")
        case (.commit, .app(let app)):
            arrive(app)
            // The runner saw it come forward. The notice of that may still be on its way.
            front = app
            finish(i, "已切到「\(app.name)」")
        case (.commit, .done(let note)):
            finish(i, note)
        default:
            fail(i, "这一步没有得到结果，已停下。")
        }
    }

    /// Steps now act in `app`; what was found elsewhere is no longer "它".
    mutating func arrive(_ app: TogetherApp?) {
        if let app { context = app }
        found = nil
    }

    mutating func finish(_ i: Int, _ note: String) {
        items[i].state = .done
        items[i].note = note
        status = note
        guard mode == .operate, !items.contains(where: { $0.isOpen }) else { return }
        switch items[i].step {
        case .browserTab: hint = .next("向下滚动")
        case .find("今天") where items[i].app?.bundleID?.lowercased() == "com.apple.ical": hint = .next("改成明天")
        case .find: hint = .next("点它")
        default: break
        }
    }

    /// A step that did not work stops the ones after it: they were said for the screen it would have left.
    mutating func fail(_ i: Int, _ why: String) {
        items[i].state = .failed
        items[i].note = why
        status = why + backNote
        dropAfter(i, "上一步没成功，未执行", stranded: true)
        // A look that failed while the sentence was still being said may yet be taken back.
        if !items[i].draft { stoppedShort() }
    }

    mutating func dropAfter(_ i: Int, _ note: String, stranded: Bool = false) {
        for j in items.indices where j > i && items[j].isOpen {
            items[j].state = .dropped
            items[j].note = note
            items[j].stranded = stranded
        }
    }

    mutating func trim() {
        while items.count > Together.maxItems, let i = items.firstIndex(where: { !$0.isOpen && $0.state != .held }) {
            items.remove(at: i)
        }
    }
}
