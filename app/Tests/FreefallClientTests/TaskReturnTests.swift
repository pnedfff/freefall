import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// No live windows or input. Each test runs the same queue as the Mac panel.
@Suite struct TaskReturnTests {
    private let a = FakeTogetherWorld.safari
    private let b = FakeTogetherWorld.calendar
    private let c = FakeTogetherWorld.notes

    private func example() -> TogetherRig {
        let rig = TogetherRig()
        rig.world.show("搜索", in: a)
        rig.world.show("明天", in: b)
        rig.world.show("周报", in: c)
        rig.operate()
        return rig
    }

    /// Freeze the first two lookups before they have produced a result.
    private func interruptTwice() -> TogetherRig {
        let rig = example()
        // Match the live workspace observer, including our own activations.
        rig.world.activated = { [weak rig] in rig?.runner.send(.front($0)) }
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.editing("切"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runDeferred() // stale first lookup and the browser checkpoint
        #expect(rig.world.front == b && rig.s.suspendedTasks.map(\.app) == [a])
        rig.runner.send(.interpose("切到备忘录，查找周报"))
        #expect(rig.s.suspendedTasks.map(\.app) == [a, b])
        return rig
    }

    @Test func theThirdLookupReturnsToTheSecondThenTheFirst() {
        let rig = interruptTwice()
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.looks == ["备忘录:周报", "日历:明天", "Safari:搜索"])
        #expect(rig.world.acts == ["activate 日历", "activate 备忘录", "activate 日历", "activate Safari"])
        #expect(rig.s.phase == .idle && rig.s.suspendedTasks.isEmpty)
        #expect(rig.world.front == a && rig.s.context == a && rig.world.marks == 3)
        #expect(rig.s.confirm == nil && rig.asked.isEmpty)
        // The active request is A again. Correcting it must not touch B or C.
        rig.world.show("历史", in: a)
        rig.runner.send(.typed("改成历史"))
        #expect(rig.world.looks.last == "Safari:历史" && rig.world.marks == 4)
    }

    @Test func bothDetoursCanArriveBeforeTheFirstWindowCheckReturns() {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runner.send(.interpose("切到备忘录，查找周报"))
        #expect(rig.s.suspendedTasks.count == 2 && rig.world.acts.isEmpty && rig.world.looks.isEmpty)
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.looks == ["备忘录:周报", "日历:明天", "Safari:搜索"])
        #expect(rig.world.acts == ["activate 备忘录", "activate 日历", "activate Safari"])
        #expect(rig.s.phase == .idle && rig.world.front == a && rig.s.suspendedTasks.isEmpty)
    }

    @Test func discardOneParentSkipsJustThatApp() throws {
        let rig = interruptTwice()
        let middle = try #require(rig.s.suspendedTasks.last?.id)
        rig.runner.send(.discardSuspended(id: middle))
        rig.runner.send(.discardSuspended(id: middle))
        #expect(rig.s.suspendedTasks.map(\.app) == [a])
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.looks == ["备忘录:周报", "Safari:搜索"])
        #expect(rig.world.front == a && rig.s.suspendedTasks.isEmpty)
    }

    @Test func stopBeforeACheckpointDoesNotEvenBringUpTheChild() {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runner.send(.escapeTwice)
        rig.deferring = false
        rig.runDeferred()
        rig.runner.send(.resume)
        #expect(rig.world.locationReads.isEmpty && rig.world.acts.isEmpty && rig.world.looks.isEmpty)
        #expect(rig.s.suspendedTasks.isEmpty && rig.s.mode == .preview)
    }

    @Test func pausingBetweenPopAndReturnNeedsAnExplicitResume() {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找 搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runDeferred()
        rig.runDeferred()
        #expect(rig.world.looks == ["日历:明天"] && rig.world.front == b)
        rig.runner.send(.pause)
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.front == b && rig.s.phase == .paused)
        rig.runner.send(.resume)
        #expect(rig.world.looks == ["日历:明天", "Safari:搜索"] && rig.world.front == a)
    }

    @Test func theSameLabelInAnotherDocumentCannotReceiveAResumedClick() {
        let rig = example()
        rig.world.documents[a.pid] = "sample-1"
        rig.runner.send(.typed("点击 搜索"))
        #expect(rig.s.confirm != nil)
        rig.world.activated = { [weak world = rig.world] app in
            if app == b { world?.documents[a.pid] = "sample-2" }
        }
        rig.runner.send(.interpose("切到日历，查找明天"))
        #expect(rig.world.acts == ["activate 日历"])
        #expect(rig.world.looks == ["Safari:搜索", "日历:明天"])
        #expect(rig.s.confirm == nil && rig.s.items.contains { $0.state == .failed })
        #expect(rig.s.status.contains("窗口") || rig.s.status.contains("文档"))
    }

    @Test func aThumbnailMayAllowActivationButNeverAuthorizeAReadOrClick() {
        for expands in [true, false] {
            let rig = example()
            rig.runner.send(.typed("点击搜索"))
            var checks = 0
            rig.world.activated = { [weak world = rig.world] app in
                if app == b { world?.missingWindows.insert(a.pid) }
                if app == a && expands { world?.missingWindows.remove(a.pid) }
            }
            rig.world.activationCheck = { app, saved in
                checks += 1
                return app == a && saved == TogetherLocation(window: UInt32(a.pid), title: a.name)
            }
            rig.runner.send(.interpose("切到日历，查找明天"))
            #expect(checks == 1 && rig.world.acts == ["activate 日历", "activate Safari"])
            #expect((rig.s.confirm != nil) == expands)
            #expect(rig.world.looks == (expands ? ["Safari:搜索", "日历:明天", "Safari:搜索"] : ["Safari:搜索", "日历:明天"]))
            if !expands { #expect(rig.s.items.last?.state == .failed) }
        }
    }

    @Test func appActivationCannotSwapOutTheCheckedWindow() {
        let rig = example()
        rig.runner.send(.typed("点击 搜索"))
        rig.world.activated = { [weak world = rig.world] app in
            if app == a { world?.missingWindows.insert(a.pid) }
        }
        rig.runner.send(.interpose("切到日历，查找明天"))
        #expect(rig.world.looks == ["Safari:搜索", "日历:明天"])
        #expect(rig.world.acts == ["activate 日历", "activate Safari"])
        #expect(rig.s.confirm == nil && rig.s.items.contains { $0.state == .failed })
    }

    @Test func aReplacementProcessOrUnknownWindowStopsBeforeActivation() {
        for replaced in [true, false] {
            let rig = example()
            rig.runner.send(.typed("点击 搜索"))
            if replaced {
                rig.world.activated = { [weak world = rig.world] app in
                    guard app == b else { return }
                    world?.apps.removeAll(where: { $0 == a })
                    world?.apps.append(TogetherApp(pid: 93, name: a.name, bundleID: a.bundleID))
                }
            } else {
                rig.world.missingWindows.insert(a.pid)
            }
            rig.runner.send(.interpose("切到日历，查找明天"))
            #expect(rig.s.confirm == nil && rig.world.acts == ["activate 日历"])
            #expect(rig.world.looks == ["Safari:搜索", "日历:明天"] && rig.asked.count == 1)
        }
    }

    @Test func returningToAnApprovalAlwaysProbesAgainAndInvalidatesItsOldButtons() throws {
        let rig = example()
        rig.runner.send(.typed("查找搜索，然后点它"))
        let old = try #require(rig.s.confirm)
        rig.world.show("搜索", in: a, x: 280)
        rig.runner.send(.interpose("切到日历，查找明天"))
        let fresh = try #require(rig.s.confirm)
        #expect(fresh.summary == old.summary && fresh.generation > old.generation)
        rig.runner.send(.confirm(generation: old.generation, id: old.id, approved: true))
        #expect(rig.s.confirm == fresh && rig.world.acts == ["activate 日历", "activate Safari"])
        rig.approve()
        #expect(rig.world.acts.last == "press 搜索 @280 in Safari")
        #expect(rig.world.looks == ["Safari:搜索", "Safari:搜索", "日历:明天", "Safari:搜索", "Safari:搜索"])
    }

    @Test func aFreshApprovalDoesNotAuthorizeAnotherDocument() throws {
        let rig = example()
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        _ = try #require(rig.s.confirm)
        rig.world.documents[a.pid] = "different-document"
        rig.approve()
        #expect(rig.world.acts == ["activate 日历", "activate Safari"])
        #expect(rig.s.confirm == nil && rig.s.items.contains { $0.state == .failed })
    }

    @Test func aFailureStopsAtTheNearestParentUntilTheUserResumes() {
        let rig = example()
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.interpose("切到日历，查找不存在"))
        #expect(rig.s.suspendedTasks.count == 1 && rig.s.phase == .paused)
        #expect(rig.world.front == b && rig.s.confirm == nil)
        rig.runner.send(.resume)
        #expect(rig.s.suspendedTasks.isEmpty && rig.world.front == a && rig.s.confirm != nil)
        #expect(rig.world.acts == ["activate 日历", "activate Safari"])
    }

    @Test func changingTheDocumentDuringTheLastLookupCannotSlipPastTheReturnGuard() throws {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找搜索，然后点它"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.deferring = false
        rig.runDeferred()
        let prompt = try #require(rig.s.confirm)
        #expect(prompt.summary.contains("搜索"))
        rig.world.beforeInput = { [weak world = rig.world] in
            world?.documents[a.pid] = "other tab"
        }
        rig.approve()
        #expect(rig.world.acts == ["activate 日历", "activate Safari"])
        #expect(rig.s.items.contains { $0.state == .failed })
    }

    @Test func returningTextMustWaitForANewFieldReview() throws {
        let rig = example()
        rig.world.front = c
        rig.runner.send(.front(c))
        rig.world.focus[c.pid] = TogetherTarget(label: "笔记", kind: "文本框", frame: .zero, pid: c.pid, handle: 1)
        rig.runner.send(.typed("输入 虚构内容"))
        let original = try #require(rig.s.confirm)
        rig.deferring = true
        rig.runner.send(.interpose("切到日历，查找明天"))
        let frame = try #require(rig.s.suspendedTasks.last)
        #expect(!frame.label.contains("虚构内容"))
        rig.world.focus[c.pid]?.handle = 2
        rig.deferring = false
        rig.runDeferred()
        let current = try #require(rig.s.confirm)
        #expect(current.generation != original.generation && current.summary.contains("虚构内容"))
        rig.runner.send(.confirm(generation: original.generation, id: original.id, approved: true))
        #expect(rig.s.confirm == current)
        rig.world.focus[c.pid]?.handle = 3
        rig.approve()
        #expect(rig.world.acts == ["activate 日历", "activate 备忘录"])
        #expect(rig.s.items.contains { $0.state == .failed })
    }

    @Test func aSecondDetourCannotRebindAPreviouslyRestoredClick() throws {
        let rig = example()
        rig.world.documents[a.pid] = "original"
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        _ = try #require(rig.s.confirm)
        rig.world.documents[a.pid] = "another"
        rig.runner.send(.interpose("切到备忘录，查找周报"))
        #expect(rig.s.confirm == nil && rig.s.items.contains { $0.state == .failed })
        #expect(rig.world.acts == ["activate 日历", "activate Safari", "activate 备忘录"])
    }

    @Test func previewNeverActivatesEvenOnAReturn() {
        let rig = example()
        rig.runner.send(.setMode(.preview))
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.acts.isEmpty && rig.asked.isEmpty && rig.s.mode == .preview)
        #expect(rig.world.front == a)
    }

    @Test func manualTakeoverDuringTheReturnGateWins() {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runDeferred()
        rig.runDeferred()
        #expect(rig.world.looks == ["日历:明天"] && rig.s.phase == .working)
        rig.runner.send(.userInput)
        rig.world.front = c
        rig.runner.send(.front(c))
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.s.phase == .paused && rig.world.acts == ["activate 日历"] && rig.world.front == c)
        rig.runner.send(.stop)
        rig.runner.send(.resume)
        #expect(rig.world.looks == ["日历:明天"] && rig.world.front == c)
    }

    @Test func aPausedReturnKeepsItsLocationUntilTheCorrectionGetsAJob() throws {
        let rig = example()
        rig.world.show("设置", in: a)
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.typed("选错了"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        #expect(rig.s.suspendedTasks.isEmpty && rig.s.awaitingCorrection && rig.s.phase == .paused)
        rig.runner.send(.typed("设置"))
        let fresh = try #require(rig.s.confirm)
        #expect(fresh.summary.contains("设置") && rig.world.front == a)
        #expect(rig.world.acts == ["activate 日历", "activate Safari"])
    }

    @Test func anUnrelatedAppComingForwardDuringAReturnDoesNotGetOverridden() {
        let rig = example()
        rig.world.activated = { [weak rig] in rig?.runner.send(.front($0)) }
        rig.deferring = true
        rig.runner.send(.typed("查找搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        rig.runDeferred()
        rig.runDeferred()
        #expect(rig.world.front == b && rig.s.phase == .working)
        // A front-app notice can beat the input tap; this is neither the
        // calendar we were leaving nor our intended destination.
        rig.world.front = c
        rig.runner.send(.front(c))
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.world.front == c && rig.s.phase == .paused)
        #expect(rig.world.acts == ["activate 日历"] && rig.world.looks == ["日历:明天"])
    }

    @Test func removingTheFinalParentAfterFailureDoesNotAdvertiseAPhantomReturn() throws {
        let rig = example()
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.interpose("查找 不存在"))
        let parent = try #require(rig.s.suspendedTasks.first)
        rig.runner.send(.discardSuspended(id: parent.id))
        #expect(rig.s.suspendedTasks.isEmpty && rig.s.phase == .idle)
        #expect(!rig.s.status.contains("回到上一件"))
        rig.runner.send(.resume)
        #expect(rig.world.acts.isEmpty && rig.s.confirm == nil)
    }

    @Test func unrelatedSuccessAfterARejectionCannotSilentlyHandBack() throws {
        let rig = example()
        rig.runner.send(.typed("点击 搜索"))
        rig.runner.send(.interpose("切到日历，点击明天"))
        let task = try #require(rig.s.confirm)
        rig.runner.send(.confirm(generation: task.generation, id: task.id, approved: false))
        #expect(rig.s.phase == .paused && rig.s.suspendedTasks.count == 1)
        rig.runner.send(.typed("查找明天"))
        #expect(rig.world.front == b && rig.s.confirm == nil && rig.s.suspendedTasks.count == 1)
        rig.runner.send(.resume)
        #expect(rig.world.front == a && rig.s.confirm != nil && rig.s.suspendedTasks.isEmpty)
    }

    @Test func onlyAnExplicitContinueCanResumeAfterTheDetourFailsOrTimesOut() throws {
        for timedOut in [false, true] {
            let rig = example()
            rig.runner.send(.typed("点击 搜索"))
            if timedOut {
                rig.runner.send(.interpose("切到日历，点击明天"))
                let prompt = try #require(rig.s.confirm)
                rig.runner.send(.timer(.confirm(generation: prompt.generation, id: prompt.id)))
            } else {
                rig.runner.send(.interpose("切到日历，查找不存在"))
            }
            #expect(rig.s.suspendedTasks.count == 1 && rig.s.phase == .paused)
            rig.runner.send(.typed("查找明天"))
            #expect(rig.s.phase == .paused && rig.world.acts == ["activate 日历"])
            #expect(rig.s.suspendedTasks.count == 1 && rig.s.confirm == nil)
            rig.runner.send(.typed("继续"))
            #expect(rig.world.front == a && rig.s.confirm != nil)
            #expect(rig.world.acts == ["activate 日历", "activate Safari"])
        }
    }

    @Test func correctingAFinishedLookupAfterADetourChecksBeforeTheNewProbe() throws {
        let rig = example()
        rig.world.show("设置", in: a)
        rig.runner.send(.typed("查找 搜索，然后点它"))
        _ = try #require(rig.s.confirm)
        rig.runner.send(.typed("选错了"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        #expect(rig.s.phase == .paused && rig.s.awaitingCorrection)
        rig.world.documents[a.pid] = "not the original page"
        rig.runner.send(.typed("设置"))
        #expect(!rig.world.looks.contains("Safari:设置") && rig.s.confirm == nil)
        #expect(rig.world.acts == ["activate 日历"])
    }

    @Test func aChildThatFailsBeforeItsFirstJobCanStillReturnManually() throws {
        for instant in [false, true] {
            let rig = example()
            rig.runner.send(.typed("点击 搜索"))
            let old = try #require(rig.s.confirm)
            rig.deferring = instant
            // No prior find in this temporary task. It fails inside the session
            // without ever issuing a runner job.
            rig.runner.send(.interpose("点它"))
            #expect(rig.s.phase == .paused && rig.s.suspendedTasks.count == 1)
            rig.runner.send(.resume)
            rig.deferring = false
            rig.runDeferred()
            #expect(rig.s.confirm != nil && rig.s.confirm != old && rig.s.suspendedTasks.isEmpty)
            #expect(rig.world.acts.isEmpty && rig.world.looks == ["Safari:搜索", "Safari:搜索"])
        }
    }

    @Test func discardingDuringSaveNeverStrandsTheChild() throws {
        let rig = example()
        rig.deferring = true
        rig.runner.send(.typed("查找 搜索"))
        rig.runner.send(.interpose("切到日历，查找明天"))
        let parent = try #require(rig.s.suspendedTasks.first)
        rig.runner.send(.discardSuspended(id: parent.id))
        rig.deferring = false
        rig.runDeferred()
        #expect(rig.s.phase == .idle && rig.world.looks == ["日历:明天"])
        #expect(rig.world.front == b && rig.s.suspendedTasks.isEmpty)
    }

    @Test func noExtraWindowReadOnNormalWork() {
        let rig = example()
        rig.runner.send(.typed("切到日历，查找明天"))
        rig.runner.send(.typed("改成今天"))
        #expect(rig.world.locationReads.isEmpty)
        #expect(TogetherLocation(window: 5, title: "") == nil)
        #expect(TogetherLocation(window: 0, title: "sample") == nil)
        #expect(TogetherLocation(window: 5, document: "a", title: "sample")
                != TogetherLocation(window: 5, document: "b", title: "sample"))
    }
}
