import Combine
import Foundation
import FreefallCore
import FreefallKit

/// The production runner gets a virtual desktop and text events only. There
/// is no SpeechCapture, screen source, input tap, front-app observer or model.
final class PracticeModel: ObservableObject {
    typealias Schedule = (Double, @escaping () -> Void) -> Void
    enum Playback { case idle, playing, paused }

    /// Session IDs are local to one runner and repeat when a lesson restarts.
    struct Review: Equatable {
        let attempt: Int
        let prompt: TogetherSession.Confirm
    }

    let desktop = SampleDesktop()
    @Published private(set) var lesson: TogetherGuide
    @Published private(set) var completed: Set<TogetherGuide> = []
    @Published private(set) var session = TogetherSession()
    @Published private(set) var playback: Playback = .idle
    @Published private(set) var transcript = ""
    @Published private(set) var draft = ""
    @Published private(set) var reachedGoal = false
    @Published private(set) var stopped = false
    @Published private(set) var insertionIssue: String?
    @Published private(set) var voiced = false
    @Published private(set) var voiceFailed = false

    private let voice: PracticeVoice?
    var hasVoice: Bool { voice != nil }

    private let schedule: Schedule
    private var runner: TogetherRunner!
    private var ticket = 0
    private var attempt = 0
    private var lastDone: Int?
    private var line = 0
    private var waitingForStep = false
    private(set) var deepestStack = 0
    private var changingSource = false
    private var inserted: String?

    init(lesson: TogetherGuide = .revise, voice: PracticeVoice? = nil, schedule: @escaping Schedule = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }) {
        self.lesson = lesson
        self.schedule = schedule
        self.voice = voice
        reset()
    }

    var review: Review? { session.confirm.map { Review(attempt: attempt, prompt: $0) } }
    var paused: Bool { playback == .paused || (playback == .idle && session.phase == .paused) }
    var busy: Bool { playback == .playing || session.phase == .working }
    var canFill: Bool { draft.isEmpty || draft == inserted }
    var first: Bool { !stopped && transcript.isEmpty && session.items.isEmpty }
    var next: TogetherGuide? { TogetherGuide.sequence.first { !completed.contains($0) } }

    /// Offer a real alternative from this little desktop, never guesses
    /// about personal data or the contents of a text field.
    var replacement: String? {
        switch session.correctionTarget {
        case .find(let name), .click(let name):
            guard desktop.front == SampleDesktop.calendar else { return nil }
            return name == "明天" ? "今天" : "明天"
        case .browserTab(let name): return name == "项目看板" ? "周报" : "项目看板"
        case .switchApp(let name): return name == "日历" ? "备忘录" : "日历"
        default: return nil
        }
    }

    func toggleVoice() {
        guard hasVoice else { return }
        voiced.toggle()
        voiceFailed = false
        if !voiced { voice?.stop() }
    }

    /// An edited sentence survives scene changes; generated samples do not.
    func choose(_ newLesson: TogetherGuide) {
        guard lesson != newLesson else { return }
        lesson = newLesson
        if draft == inserted { draft = "" }
        inserted = nil
        reset()
    }

    func reset() {
        invalidate()
        runner?.hooks = TogetherHooks()
        runner?.stop()
        attempt += 1
        lastDone = nil
        deepestStack = 0
        desktop.startOver()
        transcript = ""
        reachedGoal = false
        stopped = false
        let fresh = TogetherRunner(world: desktop)
        runner = fresh
        let delay = schedule
        fresh.foreground = { $0() }
        fresh.background = { [weak self] work in
            // Give the user time to interrupt a synthetic lookup. Return
            // order and application switches are decided by the real runner.
            delay(self?.workDelay ?? 0.42, work)
        }
        fresh.schedule = delay
        fresh.hooks.changed = { [weak self] next in self?.present(next) }
        fresh.send(.front(desktop.front))
        fresh.send(.setMode(.operate))
    }

    private var looking: Bool {
        session.items.contains {
            if case .find = $0.step { return $0.state == .probing }
            return false
        }
    }

    private var workDelay: Double {
        guard lesson == .stack, looking else { return 0.42 }
        if playback == .playing && line >= lesson.script.count { return 1.0 }
        return 3.6
    }

    func edit(_ text: String) {
        guard text != draft else { return }
        insertionIssue = nil
        if busy { pause() }
        if session.confirm != nil { runner.send(.editing(text)) }
        draft = text
        inserted = nil
    }

    func fill(_ text: String) {
        guard canFill, session.confirm == nil else { return }
        if busy { pause() }
        insertionIssue = nil
        inserted = text
        draft = text
    }

    func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let phrases = TogetherParser.parse(text, voice: false).map(\.phrase)
        // A draft may predate the demonstration and its review.
        if session.confirm != nil { runner.send(.editing(text)) }
        if text == inserted && text == lesson.command && !session.canInterpose && session.suspendedTasks.isEmpty { reset() }
        draft = ""
        inserted = nil
        if phrases == [.resume], paused { resume(); return }
        if phrases == [.pause], paused || busy { if !paused { pause() }; return }
        if phrases.contains(.end) { reset(); return }
        if busy { pause() }
        invalidate()
        if runner.session.mode == .preview { runner.send(.setMode(.operate)) }
        reachedGoal = false
        stopped = false
        transcript = text
        runner.send(.typed(text))
    }

    func interpose() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, session.canInterpose else { return }
        if busy { pause() }
        invalidate()
        let depth = session.suspendedTasks.count
        runner.send(.interpose(text))
        guard session.suspendedTasks.count > depth else {
            insertionIssue = session.status
            return
        }
        draft = ""
        inserted = nil
        transcript = text
        reachedGoal = false
    }

    func discardSuspended(_ id: Int) {
        insertionIssue = nil
        runner.send(.discardSuspended(id: id))
    }

    func answer(_ request: Review, _ yes: Bool) {
        guard !busy, request == review else { return }
        runner.send(.confirm(generation: request.prompt.generation, id: request.prompt.id, approved: yes))
    }

    func start() {
        guard session.confirm == nil, !busy else { return }
        reset()
        line = 0
        playback = .playing
        read(0)
    }

    func pause() {
        guard busy || session.confirm != nil else { return }
        let wasPlaying = playback == .playing
        invalidate()
        // Discard an unfinished prefix before pausing any *committed* job.
        // On resume only the interrupted line restarts, never a previous turn.
        runner.send(.pause)
        playback = wasPlaying ? .paused : .idle
    }

    func resume() {
        guard paused else { return }
        insertionIssue = nil
        let resumeScript = playback == .paused
        if resumeScript { playback = .playing }
        if runner.session.phase == .paused { runner.send(.resume) }
        if resumeScript { continueAfterResult() }
    }

    func stop() {
        invalidate()
        runner.send(.stop)
        stopped = true
        transcript = ""
        reachedGoal = false
    }

    private func invalidate() {
        insertionIssue = nil
        ticket += 1
        voice?.stop()
        waitingForStep = false
        playback = .idle
        simulateRecognizer(false)
    }

    /// Opening/closing this synthetic stream only creates or expires a
    /// recognition token. The default hooks are inert in this executable.
    private func simulateRecognizer(_ active: Bool) {
        guard let runner, runner.session.listening != active else { return }
        changingSource = true
        runner.send(.mic(.granted))
        changingSource = false
    }

    private func after(_ seconds: Double, _ work: @escaping (PracticeModel) -> Void) {
        let stamp = ticket
        schedule(seconds) { [weak self] in
            guard let self, stamp == self.ticket, self.playback == .playing else { return }
            work(self)
        }
    }

    private func read(_ index: Int) {
        guard playback == .playing, line < lesson.script.count else { return }
        let phrases = lesson.script[line]
        let last = index + 1 == phrases.count
        if index == 0 {
            simulateRecognizer(true)
            if voiced, voice?.play(lesson, line: line) != true {
                voiceFailed = true
                voiced = false
            }
        }
        transcript = phrases[index]
        runner.send(.heard(token: runner.session.micToken, text: transcript, isFinal: last))
        if last {
            simulateRecognizer(false)
            line += 1
            continueAfterResult()
        } else {
            // Longer than settle, shorter than end-of-speech: an app may
            // switch before the last word, but no incomplete title is used.
            after(0.70) { $0.read(index + 1) }
        }
    }

    private func continueAfterResult() {
        guard playback == .playing else { return }
        // In the stack exercise a new utterance deliberately starts while
        // the previous lookup is still running, not after it has finished.
        if canInterruptLookup {
            waitingForStep = false
            after(1.05) { $0.read(0) }
            return
        }
        if session.phase == .working {
            waitingForStep = true
            return
        }
        waitingForStep = false
        guard line < lesson.script.count, session.phase == .idle, session.items.last?.state != .failed else {
            playback = .idle
            return
        }
        after(1.20) { $0.read(0) }
    }

    private var canInterruptLookup: Bool {
        lesson == .stack && line > 0 && line < lesson.script.count && looking
    }

    private func present(_ state: TogetherSession) {
        guard !changingSource else { return }
        if let job = session.returningJob, state.items.contains(where: { $0.id == job.id && $0.state == .done }) {
            transcript = "已回到" + desktop.front.name
        }
        session = state
        deepestStack = max(deepestStack, state.suspendedTasks.count)
        if waitingForStep, state.phase != .working || canInterruptLookup { continueAfterResult() }
        guard state.phase == .idle, let last = state.items.last, last.state == .done, last.id != lastDone else { return }
        lastDone = last.id
        let done = state.items.filter { $0.state == .done }.map(\.step)
        switch lesson {
        case .stack:
            reachedGoal = deepestStack >= 2 && state.suspendedTasks.isEmpty &&
                desktop.marks == ["项目", "明天", "搜索"] && desktop.front == SampleDesktop.browser &&
                last.step == .find("搜索") && desktop.highlight == "搜索"
        case .revise:
            reachedGoal = last.step == .find("明天") && desktop.front == SampleDesktop.calendar &&
                done.contains(.find("今天")) && desktop.highlight == "明天"
        case .tab:
            reachedGoal = last.step == .scroll(up: false) && desktop.front == SampleDesktop.browser &&
                desktop.tab == "项目看板" && desktop.lower
        case .locate:
            reachedGoal = (last.step == .clickIt || last.step == .click("搜索")) &&
                done.contains(.find("搜索")) && desktop.pressed == "搜索"
        case .carry:
            reachedGoal = last.step == .typeCarried && done.contains(.grab) && desktop.written == SampleDesktop.selection
        }
        if reachedGoal { completed.insert(lesson) }
    }
}
