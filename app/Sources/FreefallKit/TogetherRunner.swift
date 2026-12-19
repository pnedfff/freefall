import CoreGraphics
import Foundation
import FreefallCore

/// Something on screen, as 「一起做」 needs it.
public struct TogetherTarget: Equatable {
    public var label: String
    /// What it is, in words: 按钮, 文本框, 文字.
    public var kind: String
    /// Quartz global points.
    public var frame: CGRect
    public var pid: Int32
    /// A password field. Never read, never typed into.
    public var secure: Bool
    /// The world's own reference to the element; 0 when it was read from the picture.
    public var handle: Int

    public init(label: String, kind: String, frame: CGRect, pid: Int32, secure: Bool = false, handle: Int = 0) {
        self.label = label
        self.kind = kind
        self.frame = frame
        self.pid = pid
        self.secure = secure
        self.handle = handle
    }
}

public enum TogetherSight: Equatable {
    case found(TogetherTarget)
    case many(Int)
    case none
    /// Not allowed to look there, in plain words (no permission, a protected window).
    case blocked(String)
}

public struct TogetherAct: Equatable {
    public var ok: Bool
    /// What happened, or why not, for the user.
    public var note: String

    public var recovery: TogetherRecovery?

    public init(ok: Bool, note: String = "", recovery: TogetherRecovery? = nil) {
        self.ok = ok
        self.note = note
        self.recovery = recovery
    }
}

/// What the session needs from the Mac. `TogetherMac` is the real one; tests use a fake.
public protocol TogetherWorld: AnyObject {
    /// Regular apps that are running, without Freefall. Main queue.
    func runningApps() -> [TogetherApp]
    /// The app in front; nil when that is Freefall. Main queue.
    func frontApp() -> TogetherApp?
    /// Ask a running app to come to the front. Main queue. Only the commit path calls it.
    func activate(_ app: TogetherApp)

    // Looking. Off the main queue. None of these changes anything.
    func locate(_ text: String, in app: TogetherApp) -> TogetherSight
    func focusedField(in app: TogetherApp) -> TogetherSight
    func selectedText(in app: TogetherApp) -> (text: String?, problem: String?)
    func sameElement(_ a: TogetherTarget, _ b: TogetherTarget) -> Bool
    /// For explicit detours only. No pixels, selections or live input handles.
    func taskLocation(in app: TogetherApp) -> TogetherLocation?
    /// Permission to bring an app back, never to read a target or act.
    func canReactivate(_ app: TogetherApp, at saved: TogetherLocation) -> Bool

    // Acting. Off the main queue. Only the commit path calls them, through the executor.
    func selectTab(_ title: String, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct
    func press(_ target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct
    func insert(_ text: String, into target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct
    func scroll(up: Bool, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct

    /// Show where the target is. Main queue.
    func mark(_ target: TogetherTarget)
    /// Forget element references and release anything held down.
    func reset()
}

public extension TogetherWorld {
    // An adapter with no window identity must never guess where to resume.
    func taskLocation(in app: TogetherApp) -> TogetherLocation? { nil }

    func canReactivate(_ app: TogetherApp, at saved: TogetherLocation) -> Bool {
        taskLocation(in: app) == saved
    }
}

/// What the app hears about. All on the main queue.
public struct TogetherHooks {
    public var changed: (TogetherSession) -> Void = { _ in }
    public var requestAccess: (Int) -> Void = { _ in }
    public var openMic: (Int) -> Void = { _ in }
    public var closeMic: () -> Void = {}
    public var askConfirm: (TogetherSession.Confirm) -> Void = { _ in }
    public var dismissConfirm: () -> Void = {}
    public var mode: (TogetherSession.Mode) -> Void = { _ in }
    public var close: () -> Void = {}
    public init() {}
}

/// Runs a `TogetherSession`: feeds it events, performs its effects, and does
/// its jobs against a `TogetherWorld`.
///
/// What it guarantees whatever the session asks for:
/// - Outside operate mode no commit job touches the world.
/// - Every job checks its generation again right before it looks, and once
///   more right before it acts; a cancelled job does neither.
/// - A click finds its target again on the screen as it is now. No position
///   from an earlier look is ever used.
/// - Text only goes into the field that had the focus when it was confirmed.
/// - Nothing waits on the main queue: looking and acting run on a serial
///   queue, and waiting for an app to come to the front is a timer.
public final class TogetherRunner {
    public private(set) var session = TogetherSession()
    public var hooks = TogetherHooks()
    public let world: TogetherWorld
    /// Replaceable in tests.
    public var schedule: (Double, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    public var background: (@escaping () -> Void) -> Void = { work in TogetherRunner.queue.async(execute: work) }
    public var foreground: (@escaping () -> Void) -> Void = { work in DispatchQueue.main.async(execute: work) }

    package static let queue = DispatchQueue(label: "freefall.together")
    package static let noApp = "请先切到要操作的应用，或说「切到 某个应用」。"

    private let lock = NSLock()
    private var floor = 0
    private var live = false
    private var inbox: [TogetherSession.Event] = []
    private var draining = false
    /// The field each confirmed "输入" was asked about, by step.
    private var fields: [Int: TogetherTarget] = [:]
    package var cancelObservation: (() -> Void)?
    // A push may fail entirely inside the session (e.g. “点它” with
    // nothing found). Capture on push, not on the first job of the child.
    private final class Checkpoint {
        var address: ReturnAddress? // nil until the worker has replied
        init(_ address: ReturnAddress? = nil) { self.address = address }
    }
    private var savedPlaces: [Int: Checkpoint] = [:]  // suspension ID
    private var resumedSteps: [Int: Checkpoint] = [:] // step ID, through confirmation
    private var waitingForPlace: TogetherJob?

    public init(world: TogetherWorld) { self.world = world }

    public func stop() {
        cancelObservation?()
        cancelObservation = nil
        savedPlaces.removeAll()
        resumedSteps.removeAll()
        cancel(below: Int.max)
    }

    /// Main queue only. Events sent while one is being handled wait their turn.
    public func send(_ event: TogetherSession.Event) {
        inbox.append(event)
        guard !draining else { return }
        draining = true
        while !inbox.isEmpty {
            let next = inbox.removeFirst()
            let depth = session.suspendedTasks.count
            let original = pendingAddress
            let effects = session.handle(next)
            // A second detour while rechecking the same task must not
            // silently replace its original identity with a different file.
            if let original, depth < session.suspendedTasks.count, let frame = session.suspendedTasks.last {
                savedPlaces[frame.id] = original
            }
            // Close the old generation before rendering or scheduling its replacement.
            for case .cancel(let generation) in effects { cancel(below: generation) }
            updatePlaces(effects)
            for frame in session.suspendedTasks where savedPlaces[frame.id] == nil {
                savePlace(frame.id, app: frame.app)
            }
            hooks.changed(session)
            for effect in effects { apply(effect) }
            // Removing a frame while it was being saved also releases the child.
            if case .discardSuspended = next { retryAfterSave() }
        }
        draining = false
    }

    func apply(_ effect: TogetherSession.Effect) {
        switch effect {
        case .requestAccess(let token): hooks.requestAccess(token)
        case .openMic(let token): hooks.openMic(token)
        case .closeMic: hooks.closeMic()
        case .timer(let timer, let after):
            schedule(after) { [weak self] in self?.send(.timer(timer)) }
        case .run(let job): run(job)
        case .cancel: break // already applied before hooks.changed
        case .askConfirm(let request): hooks.askConfirm(request)
        case .dismissConfirm: hooks.dismissConfirm()
        case .mode(let mode):
            live = mode == .operate
            hooks.mode(mode)
        case .close:
            cancel(below: Int.max)
            hooks.close()
        }
    }

    /// Jobs of an earlier generation neither look nor act from here on.
    func cancel(below generation: Int) {
        lock.lock()
        floor = max(floor, generation)
        lock.unlock()
        waitingForPlace = nil
        fields.removeAll()
        world.reset()
    }

    func alive(_ job: TogetherJob) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return job.generation >= floor
    }

    /// A late look is dropped here. A late act is still reported: it happened, and the session records that.
    func report(_ job: TogetherJob, _ outcome: TogetherOutcome) {
        if job.stage == .probe, !alive(job) { return }
        send(.result(job, outcome))
    }

    // MARK: - Temporary tasks

    /// A popped task can still be waiting for a correction or for the
    /// user to check an uncertain action. Its first job may arrive later.
    private var pendingAddress: Checkpoint? {
        guard !resumedSteps.isEmpty || !savedPlaces.isEmpty,
              let item = session.items.first(where: { $0.isOpen || $0.state == .held }) else { return nil }
        return resumedSteps[item.id] ?? item.resumeID.flatMap { savedPlaces[$0] }
    }

    /// Transfer a popped frame's guard to its first unfinished step. A
    /// second check after a new approval must still use the original place.
    private func updatePlaces(_ effects: [TogetherSession.Effect]) {
        for case .run(let job) in effects {
            guard let id = job.resumeID, !job.step.isSwitch else { continue }
            let place = savedPlaces[id] ?? Checkpoint(ReturnAddress(app: nil, location: nil))
            resumedSteps[job.id] = place
            // "Find, then click it" still belongs to this document. A
            // deliberate app or tab change establishes a different one.
            if let first = session.items.firstIndex(where: { $0.id == job.id }) {
                for item in session.items[first...] {
                    if item.step.isSwitch { break }
                    if item.isOpen { resumedSteps[item.id] = place }
                    if case .browserTab = item.step { break }
                }
            }
        }
        if !savedPlaces.isEmpty {
            savedPlaces = savedPlaces.filter { id, _ in
                session.suspendedTasks.contains { $0.id == id } ||
                    session.items.contains { $0.resumeID == id && ($0.isOpen || $0.state == .held) }
            }
        }
        if !resumedSteps.isEmpty {
            resumedSteps = resumedSteps.filter { id, _ in
                session.items.contains { $0.id == id && ($0.isOpen || $0.state == .held) }
            }
        }
    }

    /// The worker only reads the app identity. Keep the checkpoint on the
    /// main queue, even when "continue" arrives before the worker replies.
    private func savePlace(_ id: Int, app: TogetherApp?) {
        let check = Checkpoint()
        savedPlaces[id] = check
        background { [weak self, weak check] in
            guard let self, check != nil else { return }
            let location = app.flatMap { self.world.taskLocation(in: $0) }
            self.foreground {
                check?.address = ReturnAddress(app: app, location: location)
                self.retryAfterSave()
            }
        }
    }

    private func retryAfterSave() {
        guard let job = waitingForPlace else { return }
        waitingForPlace = nil
        run(job)
    }

    /// A background look normally doesn't need to activate anything. When
    /// returning, bring the verified original app back so the user sees it.
    private func returnTo(_ place: ReturnAddress, for job: TogetherJob) {
        guard let app = place.app, app == job.app, world.runningApps().contains(app) else {
            report(job, .failed("无法确认原来的应用。请切回目标窗口，重新发起这一步。"))
            return
        }
        guard live, world.frontApp() != app else { dispatch(job); return }
        guard let saved = place.location else { report(job, .failed(Self.placeChanged)); return }
        background { [weak self] in
            guard let self, self.alive(job) else { return }
            let matches = self.world.canReactivate(app, at: saved)
            self.foreground { [weak self] in
                guard let self, self.alive(job) else { return }
                guard matches else { self.report(job, .failed(Self.placeChanged)); return }
                self.bring(app, job) { [weak self] ready in
                    guard let self, self.alive(job) else { return }
                    guard ready, self.world.frontApp() == app else {
                        self.report(job, .failed("没能切回「\(app.name)」，已停止恢复。"))
                        return
                    }
                    self.dispatch(job)
                }
            }
        }
    }

    private static let placeChanged = "原窗口或文档已变，或暂时无法核对。请切回原处，重新发起这一步。"

    /// Check again on the worker at point of use, not just before activation.
    /// Normal jobs do not need an extra lookup.
    private func work(_ job: TogetherJob, in app: TogetherApp, _ body: @escaping (() -> Bool) -> Void) {
        let place = resumedSteps[job.id]?.address
        background { [weak self] in
            guard let self, self.alive(job) else { return }
            if let place, !place.matches(app, in: self.world) {
                self.foreground { self.report(job, .failed(Self.placeChanged)) }
                return
            }
            guard self.alive(job) else { return }
            body {
                self.alive(job) && (place?.matches(app, in: self.world) ?? true) && self.alive(job)
            }
        }
    }

    // MARK: - Jobs

    package func run(_ job: TogetherJob) {
        guard alive(job) else { return }
        let checkpoint = resumedSteps[job.id]
        if savedPlaces.values.contains(where: { $0.address == nil }) ||
            (checkpoint != nil && checkpoint?.address == nil) {
            // A session has at most one flight. A new generation cancels it.
            waitingForPlace = job
        } else if let place = checkpoint?.address {
            returnTo(place, for: job)
        } else {
            dispatch(job)
        }
    }

    private func dispatch(_ job: TogetherJob) {
        guard job.stage == .probe || live else {
            report(job, .failed("现在是预演，不会执行这一步。"))
            return
        }
        switch (job.stage, job.step) {
        case (.probe, .switchApp(let name)):
            report(job, resolve(name))
        case (.commit, .switchApp):
            guard let app = job.app else {
                report(job, .failed(Self.noApp))
                return
            }
            bring(app, job) { [weak self] inFront in
                self?.report(job, inFront ? .app(app) : .failed("没能切到「\(app.name)」，已停下。"))
            }
        case (.probe, .find(let text)):
            look(text, job, clicking: false)
        case (.probe, .click(let text)):
            look(text, job, clicking: true)
        case (.commit, .click(let text)):
            press(text, job)
        case (.probe, .type):
            field(job)
        case (.commit, .type(let text)):
            insert(text, job)
        case (.commit, .scroll(let up)):
            scroll(up, job)
        case (.commit, .browserTab(let title)):
            selectTab(title, job)
        case (.probe, .grab):
            grab(job)
        default:
            report(job, .failed("这一步现在做不了。"))
        }
    }

    func place(_ job: TogetherJob) -> TogetherApp? { job.app ?? world.frontApp() }

    func resolve(_ name: String) -> TogetherOutcome {
        let running = world.runningApps()
        let result = TogetherApps.key(name) == "浏览器"
            ? TogetherApps.browser(running: running, front: world.frontApp())
            : TogetherApps.resolve(name, running: running)
        switch result {
        case .one(let app):
            return .app(app)
        case .ambiguous(let apps):
            let names = apps.prefix(3).map { $0.name }.joined(separator: "、")
            return .failed("有多个应用符合「\(Together.short(name))」：\(names)。请说全名。")
        case .none:
            if TogetherApps.key(name) == "agy" {
                return .failed("没找到正在运行的 Antigravity。请先打开它，再说「切到 AGY」。")
            }
            return .failed("没有找到正在运行的「\(Together.short(name))」。一起做只前往已经打开的应用。")
        }
    }

    static func describe(_ target: TogetherTarget) -> String {
        target.label.isEmpty ? target.kind : "\(target.kind)「\(Together.short(target.label))」"
    }

    /// Why this target is left alone, or nil.
    static func refusal(_ target: TogetherTarget, clickLabel: String? = nil) -> String? {
        if target.secure { return "这是密码框，一起做不会读取或操作。" }
        if let clickLabel {
            guard !TogetherSafety.sensitive(target.label) else { return TogetherSafety.refusal }
            // A partial match is useful for highlighting, never a click target.
            guard TogetherApps.key(target.label) == TogetherApps.key(clickLabel) else {
                return "只匹配到部分文字。请说出按钮的完整名称。"
            }
        }
        return nil
    }

    static func missing(_ sight: TogetherSight, _ text: String, _ app: TogetherApp) -> String {
        switch sight {
        case .many(let n): return "「\(Together.short(text))」有 \(n) 处，请说得更具体。"
        case .blocked(let why): return why
        default: return "在「\(app.name)」里没有找到「\(Together.short(text))」。"
        }
    }

    /// 查找, and the look before a click is offered: find it and show where it is.
    func look(_ text: String, _ job: TogetherJob, clicking: Bool) {
        guard let app = place(job) else {
            report(job, .failed(Self.noApp))
            return
        }
        work(job, in: app) { [weak self] _ in
            guard let self, self.alive(job) else { return }
            let sight = self.world.locate(text, in: app)
            self.foreground {
                guard self.alive(job) else { return }
                guard case .found(let target) = sight else {
                    self.report(job, .failed(Self.missing(sight, text, app)))
                    return
                }
                if let why = Self.refusal(target, clickLabel: clicking ? text : nil) {
                    self.report(job, .failed(why))
                    return
                }
                self.world.mark(target)
                self.report(job, .found(Self.describe(target)))
            }
        }
    }

    /// The click itself, after its confirmation: bring the app forward, find the target again, press it.
    func press(_ text: String, _ job: TogetherJob) {
        guard let app = place(job) else {
            report(job, .failed(Self.noApp))
            return
        }
        bring(app, job) { [weak self] inFront in
            guard let self else { return }
            guard inFront else {
                self.report(job, .failed("「\(app.name)」没有到前台，已停下。"))
                return
            }
            self.work(job, in: app) { current in
                guard self.alive(job) else { return }
                let sight = self.world.locate(text, in: app)
                let outcome: TogetherOutcome
                if case .found(let target) = sight {
                    if let why = Self.refusal(target, clickLabel: text) {
                        outcome = .failed(why)
                    } else {
                        guard self.alive(job) else { return }  // the last look before anything is touched
                        let act = self.world.press(target, in: app, whileCurrent: current)
                        outcome = act.ok ? .done("已点击\(Self.describe(target))。") : .failed(act.note)
                    }
                } else {
                    outcome = .failed(Self.missing(sight, text, app))
                }
                self.foreground { self.report(job, outcome) }
            }
        }
    }

    /// The look before typing is offered: which field has the keyboard focus.
    func field(_ job: TogetherJob) {
        guard let app = place(job) else {
            report(job, .failed(Self.noApp))
            return
        }
        work(job, in: app) { [weak self] _ in
            guard let self, self.alive(job) else { return }
            let sight = self.world.focusedField(in: app)
            self.foreground {
                guard self.alive(job) else { return }
                switch sight {
                case .found(let target):
                    if let why = Self.refusal(target) {
                        self.report(job, .failed(why))
                        return
                    }
                    self.fields[job.id] = target
                    self.world.mark(target)
                    self.report(job, .found(Self.describe(target)))
                case .blocked(let why):
                    self.report(job, .failed(why))
                default:
                    self.report(job, .failed("「\(app.name)」里没有正在输入的文本框。请先点一下要输入的位置。"))
                }
            }
        }
    }

    /// Typing, after its confirmation, into the same field that was confirmed.
    func insert(_ text: String, _ job: TogetherJob) {
        guard let app = place(job), let expected = fields[job.id] else {
            report(job, .failed("输入位置没有确认过，已停下。"))
            return
        }
        bring(app, job) { [weak self] inFront in
            guard let self else { return }
            guard inFront else {
                self.report(job, .failed("「\(app.name)」没有到前台，已停下。"))
                return
            }
            self.work(job, in: app) { current in
                guard self.alive(job) else { return }
                let sight = self.world.focusedField(in: app)
                let outcome: TogetherOutcome
                if case .found(let now) = sight, !now.secure, self.world.sameElement(expected, now) {
                    guard self.alive(job) else { return }
                    let act = self.world.insert(text, into: now, in: app, whileCurrent: current)
                    outcome = act.ok ? .done(act.note.isEmpty ? "已输入。" : act.note) : .failed(act.note)
                } else {
                    outcome = .failed("输入位置变了，已停下。")
                }
                self.foreground { self.report(job, outcome) }
            }
        }
    }

    func selectTab(_ title: String, _ job: TogetherJob) {
        guard let app = place(job), TogetherApps.isBrowser(app) else {
            report(job, .failed("找不到已打开的浏览器。请先打开目标窗口。"))
            return
        }
        bring(app, job) { [weak self] inFront in
            guard let self else { return }
            guard inFront else {
                self.report(job, .failed("浏览器没能切到前台，已停下。"))
                return
            }
            self.work(job, in: app) { _ in
                // Selecting the tab intentionally changes the document title.
                guard self.alive(job) else { return }
                let result = self.world.selectTab(title, in: app) { self.alive(job) }
                let outcome: TogetherOutcome = result.ok ? .done(result.note) : .failed(result.note, recovery: result.recovery)
                self.foreground { self.report(job, outcome) }
            }
        }
    }

    func scroll(_ up: Bool, _ job: TogetherJob) {
        guard let app = place(job) else {
            report(job, .failed(Self.noApp))
            return
        }
        bring(app, job) { [weak self] inFront in
            guard let self else { return }
            guard inFront else {
                self.report(job, .failed("「\(app.name)」没有到前台，已停下。"))
                return
            }
            self.work(job, in: app) { current in
                guard self.alive(job) else { return }
                let act = self.world.scroll(up: up, in: app, whileCurrent: current)
                let outcome: TogetherOutcome = act.ok ? .done(up ? "已向上滚动。" : "已向下滚动。") : .failed(act.note)
                self.foreground { self.report(job, outcome) }
            }
        }
    }

    /// Read the selected text of the app. It stays in memory for the next step; the clipboard is not used.
    func grab(_ job: TogetherJob) {
        guard let app = place(job) else {
            report(job, .failed(Self.noApp))
            return
        }
        work(job, in: app) { [weak self] _ in
            guard let self, self.alive(job) else { return }
            let read = self.world.selectedText(in: app)
            self.foreground {
                guard self.alive(job) else { return }
                guard let text = read.text, !text.isEmpty else {
                    self.report(job, .failed(read.problem ?? "没有读到选中的文字。请先在「\(app.name)」里选中一段文字。"))
                    return
                }
                guard text.count <= CommandParser.maxTypeChars else {
                    self.report(job, .failed("选中的文字太长（\(text.count) 字），请少选一些。"))
                    return
                }
                self.report(job, .selection(text))
            }
        }
    }

    // MARK: - Front app

    /// Make `app` the app in front and say whether it is. Waits with a timer, never by blocking.
    func bring(_ app: TogetherApp, _ job: TogetherJob, then: @escaping (Bool) -> Void) {
        guard alive(job) else { return }
        if world.frontApp()?.pid == app.pid {
            then(true)
            return
        }
        world.activate(app)
        waitForFront(app, job, tries: 12, then: then)
    }

    func waitForFront(_ app: TogetherApp, _ job: TogetherJob, tries: Int, then: @escaping (Bool) -> Void) {
        schedule(0.12) { [weak self] in
            guard let self, self.alive(job) else { return }
            if self.world.frontApp()?.pid == app.pid {
                then(true)
            } else if tries <= 1 {
                then(false)
            } else {
                self.waitForFront(app, job, tries: tries - 1, then: then)
            }
        }
    }
}
