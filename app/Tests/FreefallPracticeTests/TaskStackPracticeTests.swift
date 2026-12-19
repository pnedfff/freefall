import Testing
import FreefallCore
@testable import FreefallPractice

@Suite struct TaskStackPracticeTests {
    private func until(_ clock: ScriptClock, _ condition: () -> Bool) -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            clock.advance(0.05)
        }
        return condition()
    }

    @Test func theNarratedDemoReallyRunsThreeJobsAndReturnsInReverseOrder() throws {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.start()
        try #require(until(clock) { model.desktop.front == SampleDesktop.calendar && model.session.suspendedTasks.count == 1 })
        #expect(model.desktop.marks.isEmpty)
        try #require(until(clock) { model.desktop.front == SampleDesktop.editor && model.session.suspendedTasks.count == 2 })
        #expect(model.session.suspendedTasks.map(\.app) == [SampleDesktop.browser, SampleDesktop.calendar])
        #expect(model.desktop.marks.isEmpty && model.review == nil)
        try #require(until(clock) { model.desktop.marks.count == 1 })
        #expect(model.desktop.marks == ["项目"] && model.session.suspendedTasks.count == 1)
        try #require(until(clock) { model.desktop.marks.count == 2 })
        #expect(model.desktop.marks == ["项目", "明天"] && model.session.suspendedTasks.isEmpty)
        clock.advance(8)
        #expect(model.desktop.marks == ["项目", "明天", "搜索"])
        #expect(model.desktop.front == SampleDesktop.browser && model.desktop.highlight == "搜索")
        #expect(model.reachedGoal && model.completed == [.stack] && !model.busy && !model.paused)
        #expect(model.desktop.pressed.isEmpty && model.desktop.written.isEmpty && model.deepestStack == 2)
    }

    @Test func manualDetoursDoNotDependOnTheNarratedScript() throws {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.fill(model.lesson.command)
        model.submit()
        try #require(until(clock) { model.session.items.last?.state == .probing && model.session.items.last?.step == .find("搜索") })
        model.fill("切到日历，查找明天")
        #expect(model.paused && model.session.canInterpose)
        model.interpose()
        try #require(until(clock) { model.session.items.last?.step == .find("明天") && model.session.items.last?.state == .probing })
        model.edit("切到 AGY，查找项目")
        model.interpose()
        #expect(model.draft.isEmpty && model.session.suspendedTasks.count == 2 && model.playback == .idle)
        clock.advance(32)
        #expect(model.reachedGoal && model.desktop.marks == ["项目", "明天", "搜索"])
    }

    @Test func removingTheMiddleDetourChangesTheActualTrace() throws {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.start()
        try #require(until(clock) { model.session.suspendedTasks.count == 2 })
        let middle = try #require(model.session.suspendedTasks.last)
        model.discardSuspended(middle.id)
        #expect(model.session.suspendedTasks.map(\.app) == [SampleDesktop.browser])
        clock.advance(30)
        #expect(model.desktop.marks == ["项目", "搜索"] && model.desktop.front == SampleDesktop.browser)
        #expect(!model.reachedGoal && model.completed.isEmpty && model.session.suspendedTasks.isEmpty)
    }

    @Test func pausingTheLastLookupDoesNotUnwindUntilResumed() throws {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.start()
        try #require(until(clock) { model.desktop.front == SampleDesktop.editor && model.session.items.last?.state == .probing })
        model.pause()
        clock.advance(17)
        #expect(model.paused && model.session.suspendedTasks.count == 2 && model.desktop.marks.isEmpty)
        model.resume()
        clock.advance(22)
        #expect(model.reachedGoal && model.desktop.marks == ["项目", "明天", "搜索"])
    }

    @Test func stoppingOrChangingTheLessonDropsEveryPendingReturn() throws {
        for change in [true, false] {
            let clock = ScriptClock()
            let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
            model.start()
            try #require(until(clock) { model.session.suspendedTasks.count == 2 })
            if change { model.choose(.revise) }
            else { model.stop() }
            let original = model.desktop.front
            clock.advance(40)
            model.resume()
            #expect(model.session.suspendedTasks.isEmpty && model.desktop.front == original)
            #expect(model.desktop.marks.isEmpty && !model.busy && model.review == nil)
        }
    }

    @Test func failureRequiresContinueAndSwitchingTheOriginalTabIsNotASafeReturn() {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.edit("查找搜索")
        model.submit()
        model.edit("切到日历，查找不存在")
        model.interpose()
        clock.advance(15)
        #expect(model.paused && model.session.suspendedTasks.count == 1 && model.desktop.marks.isEmpty)
        model.resume()
        clock.advance(15)
        #expect(model.desktop.marks == ["搜索"] && model.desktop.front == SampleDesktop.browser)
        model.reset()
        model.edit("查找搜索")
        model.submit()
        model.edit("打开浏览器的项目看板网页")
        model.interpose()
        clock.advance(20)
        #expect(model.desktop.tab == "项目看板" && model.desktop.marks.isEmpty)
        #expect(model.session.items.contains { $0.state == .failed } && !model.reachedGoal)
    }

    @Test func rejectedInsertionKeepsTheDraftAndTheOriginalTask() {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .stack, schedule: clock.schedule)
        model.edit("查找搜索")
        model.submit()
        model.edit("不支持的临时任务")
        model.interpose()
        #expect(model.paused && model.draft == "不支持的临时任务" && model.insertionIssue != nil)
        #expect(model.session.suspendedTasks.isEmpty && model.desktop.marks.isEmpty)
        model.resume()
        clock.advance(5)
        #expect(model.desktop.marks == ["搜索"] && model.insertionIssue == nil)
        #expect(model.draft == "不支持的临时任务")
    }

    @Test func switchingBackNeverRestoresConsentToWrite() throws {
        let clock = ScriptClock()
        let model = PracticeModel(lesson: .carry, schedule: clock.schedule)
        model.start()
        clock.advance(6)
        let old = try #require(model.review)
        model.edit("切到日历，查找明天")
        model.interpose()
        clock.advance(6)
        let new = try #require(model.review)
        #expect(new != old && new.prompt.summary.contains(SampleDesktop.selection))
        #expect(model.desktop.written.isEmpty && model.desktop.front == SampleDesktop.notes)
        model.answer(old, true)
        clock.advance(0.6)
        #expect(model.review == new && model.desktop.written.isEmpty)
        model.answer(new, true)
        clock.advance(2)
        #expect(model.desktop.written == SampleDesktop.selection && model.reachedGoal)
    }
}
