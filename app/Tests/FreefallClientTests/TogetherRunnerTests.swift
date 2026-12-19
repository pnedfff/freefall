import CoreGraphics
import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// A Mac made of dictionaries. It records everything that would have changed something.
final class FakeTogetherWorld: TogetherWorld {
    static let notes = TogetherApp(pid: 11, name: "备忘录", bundleID: "com.apple.Notes")
    static let calendar = TogetherApp(pid: 12, name: "日历", bundleID: "com.apple.iCal")
    static let safari = TogetherApp(pid: 13, name: "Safari", bundleID: "com.apple.Safari")

    var apps = [FakeTogetherWorld.notes, FakeTogetherWorld.calendar, FakeTogetherWorld.safari]
    var front: TogetherApp? = FakeTogetherWorld.safari
    /// Apps that do not come to the front when asked.
    var stuck: Set<Int32> = []
    /// What each app shows, by its text.
    var shown: [Int32: [String: TogetherTarget]] = [:]
    var focus: [Int32: TogetherTarget] = [:]
    var selected: [Int32: String] = [:]
    var blocked: String?
    var typed = TogetherAct(ok: true, note: "已输入，并已读回确认。")
    /// Everything that changed something, in order.
    var beforeInput: (() -> Void)?
    var activated: ((TogetherApp) -> Void)?
    var documents: [Int32: String] = [:]
    var missingWindows: Set<Int32> = []
    var locationReads: [Int32] = []
    var activationCheck: ((TogetherApp, TogetherLocation) -> Bool)?
    var acts: [String] = []
    var looks: [String] = []
    var marks = 0
    var browserWindows: [MockBrowserControl] = []
    var tabProblem: TogetherAct?

    func show(_ label: String, in app: TogetherApp, x: CGFloat = 100) {
        shown[app.pid, default: [:]][label] = TogetherTarget(label: label, kind: "按钮", frame: CGRect(x: x, y: 40, width: 80, height: 24), pid: app.pid)
    }

    func runningApps() -> [TogetherApp] { apps }
    func frontApp() -> TogetherApp? { front }

    func taskLocation(in app: TogetherApp) -> TogetherLocation? {
        locationReads.append(app.pid)
        guard apps.contains(app), !missingWindows.contains(app.pid) else { return nil }
        return TogetherLocation(window: UInt32(app.pid), document: documents[app.pid], title: app.name)
    }

    func canReactivate(_ app: TogetherApp, at saved: TogetherLocation) -> Bool {
        if let activationCheck { return activationCheck(app, saved) }
        return taskLocation(in: app) == saved
    }

    func activate(_ app: TogetherApp) {
        acts.append("activate \(app.name)")
        if !stuck.contains(app.pid) {
            front = app
            activated?(app)
        }
    }

    func locate(_ text: String, in app: TogetherApp) -> TogetherSight {
        looks.append("\(app.name):\(text)")
        if let blocked { return .blocked(blocked) }
        guard let target = shown[app.pid]?[text] else { return .none }
        return .found(target)
    }

    func focusedField(in app: TogetherApp) -> TogetherSight {
        looks.append("\(app.name):focus")
        if let blocked { return .blocked(blocked) }
        guard let target = focus[app.pid] else { return .none }
        return .found(target)
    }

    func selectedText(in app: TogetherApp) -> (text: String?, problem: String?) { (selected[app.pid], nil) }

    func sameElement(_ a: TogetherTarget, _ b: TogetherTarget) -> Bool { a.handle != 0 && a.handle == b.handle }

    func selectTab(_ title: String, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        if let tabProblem { return tabProblem }
        looks.append("\(app.name):tab:\(title)")
        return BrowserTabs.select(title, windows: browserWindows, whileCurrent: whileCurrent) { _, _, name in
            beforeInput?()
            guard whileCurrent(), front == app else { return BrowserTabs.stopped }
            acts.append("tab \(name) in \(app.name)")
            return TogetherAct(ok: true, note: "已切到「\(name)」。")
        }
    }

    func press(_ target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        beforeInput?()
        guard whileCurrent() else { return TogetherAct(ok: false, note: "已打断") }
        acts.append("press \(target.label) @\(Int(target.frame.minX)) in \(app.name)")
        return TogetherAct(ok: true)
    }

    func insert(_ text: String, into target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        beforeInput?()
        guard whileCurrent() else { return TogetherAct(ok: false, note: "已打断") }
        acts.append("insert \(text) in \(app.name)")
        return typed
    }

    func scroll(up: Bool, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        beforeInput?()
        guard whileCurrent() else { return TogetherAct(ok: false, note: "已打断") }
        acts.append("scroll \(up ? "up" : "down") in \(app.name)")
        return TogetherAct(ok: true)
    }

    func mark(_ target: TogetherTarget) { marks += 1 }
    func reset() {}
}

/// A runner on the fake Mac. Looking and acting run inline (or wait for the
/// test when `deferring`); the session's timers wait for the test.
final class TogetherRig {
    let world: FakeTogetherWorld
    let runner: TogetherRunner
    var timers: [(delay: Double, work: () -> Void)] = []
    var deferred: [() -> Void] = []
    var deferring = false
    var asked: [TogetherSession.Confirm] = []
    var dismissed = 0
    var micTokens: [Int] = []
    var micClosed = 0
    var modes: [TogetherSession.Mode] = []
    var closed = 0

    init() {
        let mac = FakeTogetherWorld()
        world = mac
        runner = TogetherRunner(world: mac)
        runner.foreground = { work in work() }
        runner.background = { [unowned self] work in
            if self.deferring { self.deferred.append(work) } else { work() }
        }
        // Waiting for an app to come forward is short and runs at once; the session's own timers are kept.
        runner.schedule = { [unowned self] delay, work in
            if delay < 0.2 { work() } else { self.timers.append((delay: delay, work: work)) }
        }
        runner.hooks.askConfirm = { [unowned self] request in self.asked.append(request) }
        runner.hooks.dismissConfirm = { [unowned self] in self.dismissed += 1 }
        runner.hooks.openMic = { [unowned self] token in self.micTokens.append(token) }
        runner.hooks.closeMic = { [unowned self] in self.micClosed += 1 }
        runner.hooks.mode = { [unowned self] mode in self.modes.append(mode) }
        runner.hooks.close = { [unowned self] in self.closed += 1 }
    }

    var s: TogetherSession { runner.session }
    var states: [TogetherSession.Item.State] { s.items.map { $0.state } }

    /// Operate mode, with the app that is in front as the place to act.
    func operate() {
        runner.send(.front(world.front))
        runner.send(.setMode(.operate))
    }

    func say(_ text: String, whole: Bool = false) {
        runner.send(.heard(token: micTokens.last ?? 0, text: text, isFinal: whole))
    }

    func approve() {
        guard let request = s.confirm else { return }
        runner.send(.confirm(generation: request.generation, id: request.id, approved: true))
    }

    /// Run the session's timers that were set for this delay.
    func fire(_ delay: Double) {
        let due = timers.filter { $0.delay == delay }
        timers.removeAll { $0.delay == delay }
        for timer in due { timer.work() }
    }

    func runDeferred() {
        let work = deferred
        deferred = []
        for each in work { each() }
    }
}

/// 「一起做」 against a fake Mac: the production runner and session, no
/// screen, no microphone, no input events, no other app.
@Suite struct TogetherRunnerTests {
    let notes = FakeTogetherWorld.notes
    let calendar = FakeTogetherWorld.calendar
    let safari = FakeTogetherWorld.safari

    func field(_ handle: Int, secure: Bool = false) -> TogetherTarget {
        TogetherTarget(label: secure ? "" : "标题", kind: "文本框", frame: CGRect(x: 10, y: 10, width: 200, height: 20), pid: notes.pid,
                       secure: secure, handle: handle)
    }

    @Test func previewLooksButNeverTouchesAnything() {
        let rig = TogetherRig()
        rig.world.show("搜索", in: notes)
        rig.world.focus[notes.pid] = field(1)
        rig.runner.send(.front(rig.world.front))
        rig.runner.send(.typed("切到 备忘录，点击 搜索，输入 你好，然后向下滚动"))
        #expect(rig.world.acts.isEmpty && rig.world.front == safari)
        #expect(rig.world.looks == ["备忘录:搜索", "备忘录:focus"])
        #expect(rig.states == [.done, .done, .done, .done])
        #expect(rig.asked.isEmpty && rig.world.marks == 2)
        // A commit job that reached the runner outside operate mode would still do nothing.
        rig.runner.run(TogetherJob(generation: rig.s.generation, id: 99, step: .click("搜索"), stage: .commit, app: notes))
        rig.runner.run(TogetherJob(generation: rig.s.generation, id: 98, step: .switchApp("备忘录"), stage: .commit, app: notes))
        #expect(rig.world.acts.isEmpty && rig.world.front == safari)
    }

    @Test func aClickIsAskedAboutAndFindsItsTargetAgain() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.show("搜索", in: notes, x: 100)
        rig.operate()
        rig.runner.send(.typed("点击 搜索"))
        #expect(rig.asked.count == 1 && rig.world.acts.isEmpty)
        #expect(rig.world.looks == ["备忘录:搜索"])
        // The button moves before the answer comes: the old position is not used.
        rig.world.show("搜索", in: notes, x: 300)
        rig.approve()
        #expect(rig.world.acts == ["press 搜索 @300 in 备忘录"])
        #expect(rig.world.looks == ["备忘录:搜索", "备忘录:搜索"])
        #expect(rig.states == [.done] && rig.dismissed == 1)
        // Gone by the time of the answer: nothing is pressed.
        rig.runner.send(.typed("点击 搜索"))
        rig.world.shown[notes.pid] = [:]
        rig.approve()
        #expect(rig.world.acts.count == 1 && rig.states == [.done, .failed])
    }

    @Test func speechStartsEarlyButOnlyAWholeRequestMayAsk() {
        // Preview: the app is found while the sentence goes on, and nothing switches.
        let preview = TogetherRig()
        preview.world.show("搜索", in: notes)
        preview.runner.send(.front(preview.world.front))
        preview.runner.send(.mic(.granted))
        preview.say("切到备忘录点击搜索")
        #expect(preview.world.acts.isEmpty && preview.s.context == notes)
        // Operate: the named app comes forward while the sentence goes on.
        let rig = TogetherRig()
        rig.world.show("搜索", in: notes)
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.say("切到备忘录点击搜索")
        #expect(rig.world.acts == ["activate 备忘录"] && rig.world.looks.isEmpty)
        rig.fire(Together.settleSeconds)
        // Found. A partial transcript asks nothing and clicks nothing.
        #expect(rig.world.looks == ["备忘录:搜索"] && rig.asked.isEmpty)
        rig.fire(Together.quietSeconds)
        #expect(rig.asked.count == 1 && rig.world.acts == ["activate 备忘录"])
        rig.approve()
        #expect(rig.world.acts == ["activate 备忘录", "press 搜索 @100 in 备忘录"])
        // One press on the microphone served the whole exchange.
        #expect(rig.micTokens.count == 1 && rig.s.listening)
        rig.say("切到备忘录点击搜索向下滚动")
        rig.fire(Together.quietSeconds)
        #expect(rig.world.acts.last == "scroll down in 备忘录" && rig.world.acts.count == 3)
    }

    @Test func aChainAcrossAppsStopsWhenAnAppDoesNotComeForward() {
        let rig = TogetherRig()
        rig.world.show("项目", in: notes)
        rig.world.show("今天", in: calendar)
        rig.world.stuck = [calendar.pid]
        rig.operate()
        rig.runner.send(.typed("切到 备忘录，查找 项目，再切到日历，查找 今天"))
        #expect(rig.world.acts == ["activate 备忘录", "activate 日历"])
        #expect(rig.world.looks == ["备忘录:项目"])
        #expect(rig.states == [.done, .done, .failed, .dropped])
        #expect(rig.s.status == "没能切到「日历」，已停下。" && rig.world.front == notes)
        // Once it does come forward, the same words go through, each step in its own app.
        rig.world.stuck = []
        rig.runner.send(.typed("切到 日历，查找 今天"))
        #expect(rig.world.looks == ["备忘录:项目", "日历:今天"] && rig.world.front == calendar)
        rig.runner.send(.typed("不是今天，改成明天"))
        #expect(rig.world.looks.last == "日历:明天" && rig.s.status.contains("明天"))
    }

    @Test func aCancelledJobNeitherLooksNorActs() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.show("搜索", in: notes)
        rig.operate()
        rig.deferring = true
        rig.runner.send(.typed("点击 搜索"))
        #expect(rig.deferred.count == 1 && rig.world.looks.isEmpty)
        // Paused before the look has run: when it does run, it is over already.
        rig.runner.send(.pause)
        rig.runDeferred()
        #expect(rig.world.looks.isEmpty && rig.asked.isEmpty)
        // "继续" looks again, under a new generation, and asks.
        rig.runner.send(.resume)
        rig.runDeferred()
        #expect(rig.world.looks.count == 1 && rig.asked.count == 1)
        rig.approve()
        #expect(rig.deferred.count == 1)
        // Stopped by a word while the click is about to happen.
        rig.runner.send(.typed("等一下"))
        rig.runDeferred()
        #expect(rig.world.acts.isEmpty && rig.world.looks.count == 1)
        #expect(rig.s.phase == .paused && rig.states == [.held])
    }

    @Test func textGoesOnlyIntoTheFieldThatWasConfirmed() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.focus[notes.pid] = field(1)
        rig.operate()
        rig.runner.send(.typed("输入 你好"))
        #expect(rig.asked.first?.summary == "在「备忘录」输入“你好”")
        // The focus moves before the answer.
        rig.world.focus[notes.pid] = field(2)
        rig.approve()
        #expect(rig.world.acts.isEmpty)
        #expect(rig.states == [.failed] && rig.s.status == "输入位置变了，已停下。")
        // The same field: typed, and the read-back is reported.
        rig.runner.send(.typed("输入 你好"))
        rig.approve()
        #expect(rig.world.acts == ["insert 你好 in 备忘录"])
        #expect(rig.s.items.last?.note == "已输入，并已读回确认。")
        // A password field is never offered.
        rig.world.focus[notes.pid] = field(3, secure: true)
        rig.runner.send(.typed("输入 你好"))
        #expect(rig.asked.count == 2 && rig.s.status.contains("密码框"))
        #expect(rig.world.acts.count == 1)
    }

    @Test func aReadBackThatFailsStopsWhatFollows() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.focus[notes.pid] = field(1)
        rig.world.show("保存", in: notes)
        rig.world.typed = TogetherAct(ok: false, note: "输入后没有读回这段文字，已停下。")
        rig.operate()
        rig.runner.send(.typed("输入 你好，然后查找 保存"))
        rig.approve()
        #expect(rig.states == [.failed, .dropped])
        #expect(rig.s.status == "输入后没有读回这段文字，已停下。")
        #expect(rig.world.looks == ["备忘录:focus", "备忘录:focus"])
    }

    @Test func missingPermissionsAreSaidAndNothingRuns() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.blocked = "在其他应用里查找，需要「辅助功能」或「录屏」权限。"
        rig.runner.send(.front(notes))
        rig.runner.send(.typed("查找 项目，然后点击 搜索"))
        #expect(rig.states == [.failed, .dropped])
        #expect(rig.s.status == "在其他应用里查找，需要「辅助功能」或「录屏」权限。")
        #expect(rig.world.acts.isEmpty && rig.world.marks == 0)
        // With no app to act in, it says so.
        let nowhere = TogetherRig()
        nowhere.world.front = nil
        nowhere.runner.send(.typed("查找 项目"))
        #expect(nowhere.states == [.failed] && nowhere.s.status == TogetherRunner.noApp)
        #expect(nowhere.world.looks.isEmpty)
    }

    @Test func aSensitiveLabelIsRefusedEvenWhenTheWordsWereNot() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.shown[notes.pid] = ["发": TogetherTarget(label: "发送", kind: "按钮", frame: CGRect(x: 5, y: 5, width: 60, height: 24), pid: notes.pid)]
        rig.operate()
        rig.runner.send(.typed("点击 发"))
        #expect(rig.asked.isEmpty && rig.world.acts.isEmpty)
        #expect(rig.s.status == TogetherSafety.refusal)
        // Finding it is still allowed.
        rig.runner.send(.typed("查找 发"))
        #expect(rig.states == [.failed, .done] && rig.world.acts.isEmpty)
    }

    @Test func selectedTextGoesToAnotherAppWithoutTheClipboard() {
        let rig = TogetherRig()
        rig.world.selected[safari.pid] = "合同编号 A-17"
        rig.world.focus[notes.pid] = field(1)
        rig.operate()
        rig.runner.send(.typed("把选中的文字输入到备忘录"))
        #expect(rig.asked.first?.summary == "在「备忘录」输入“合同编号 A-17”")
        #expect(rig.world.acts == ["activate 备忘录"])
        rig.approve()
        #expect(rig.world.acts == ["activate 备忘录", "insert 合同编号 A-17 in 备忘录"])
        // Nothing selected: it stops before going anywhere.
        rig.world.selected = [:]
        rig.runner.send(.typed("把选中的文字输入到日历"))
        #expect(rig.s.status.contains("没有读到选中的文字") && rig.world.front == notes)
    }

    @Test func escapeTwiceLeavesNothingThatCouldAct() {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.show("搜索", in: notes)
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.runner.send(.typed("点击 搜索"))
        let old = rig.asked[0]
        rig.runner.send(.escapeTwice)
        #expect(rig.modes == [.operate, .preview] && rig.micClosed == 1 && rig.dismissed == 1)
        rig.runner.send(.confirm(generation: old.generation, id: old.id, approved: true))
        rig.runner.send(.resume)
        #expect(rig.world.acts.isEmpty && rig.s.phase == .idle && rig.s.mode == .preview && !rig.s.listening)
        // Ending closes the session once and for all.
        rig.runner.send(.end)
        rig.runner.send(.typed("查找 搜索"))
        #expect(rig.closed == 1 && rig.s.phase == .ended && rig.world.looks.count == 1)
    }

    @Test func aControlAndTheTextInsideItAreOnePlace() {
        typealias Candidate = TogetherMac.Candidate
        let button = Candidate(label: "搜索", frame: CGRect(x: 0, y: 0, width: 100, height: 30), exact: true, pressable: true)
        let inner = Candidate(label: "搜索", frame: CGRect(x: 10, y: 5, width: 60, height: 20), exact: true, pressable: false)
        let far = Candidate(label: "搜索", frame: CGRect(x: 400, y: 0, width: 100, height: 30), exact: true, pressable: true)
        let partial = Candidate(label: "搜索历史", frame: CGRect(x: 0, y: 200, width: 120, height: 30), exact: false, pressable: true)
        let row = Candidate(label: "项目", frame: CGRect(x: 0, y: 0, width: 300, height: 24), exact: true, pressable: false)
        let text = Candidate(label: "项目", frame: CGRect(x: 8, y: 2, width: 40, height: 20), exact: true, pressable: false)
        let one = TogetherMac.pick([inner, button])
        #expect(one.index == 1 && one.count == 1)
        // Two places with the same name: the target is not clear, so there is none.
        let two = TogetherMac.pick([button, far])
        #expect(two.index == nil && two.count == 2)
        // The whole name beats a longer one that holds it.
        #expect(TogetherMac.pick([partial, button]).index == 1)
        #expect(TogetherMac.pick([partial]).index == 0)
        #expect(TogetherMac.pick([row, text]).index == 1)
        #expect(TogetherMac.pick([]).count == 0)
    }
}
