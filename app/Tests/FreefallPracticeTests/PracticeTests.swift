import Testing
import FreefallCore
@testable import FreefallPractice

/// A monotonic clock for the speech cadence and the runner's real timers.
final class ScriptClock {
    private var now = 0.0
    private var events: [(due: Double, run: () -> Void)] = []
    func schedule(_ delay: Double, _ work: @escaping () -> Void) {
        events.append((now + delay, work))
    }
    func advance(_ seconds: Double) {
        let target = now + seconds
        while let i = events.indices.min(by: { events[$0].due < events[$1].due }), events[i].due <= target {
            let event = events.remove(at: i)
            now = event.due
            event.run()
        }
        now = target
    }
}

@Suite struct PracticeTests {
    @Test func changesApplicationBeforeTheSentenceEnds() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.start()
        clock.advance(0.8)
        #expect(model.transcript == "切到日历" && model.desktop.front == SampleDesktop.browser)
        clock.advance(0.52)
        #expect(model.desktop.front == SampleDesktop.calendar && model.transcript == "切到日历")
        #expect(model.desktop.highlight.isEmpty && !model.reachedGoal)
        clock.advance(1.5)
        #expect(model.desktop.highlight == "今天" && !model.reachedGoal)
        clock.advance(6)
        #expect(model.desktop.highlight == "明天" && model.reachedGoal)
        #expect(model.playback == .idle && model.completed == [.revise])
        #expect(model.desktop.pressed.isEmpty)
    }

    @Test func demonstrationsNeedExplicitConfirmation() throws {
        for topic in [TogetherGuide.locate, .carry] {
            let clock = ScriptClock()
            let model = PracticeModel(schedule: clock.schedule)
            model.choose(topic)
            model.start()
            clock.advance(9)
            let request = try #require(model.review)
            #expect(model.desktop.pressed.isEmpty && model.desktop.written.isEmpty && model.completed.isEmpty)
            #expect(model.playback == .idle)
            model.answer(request, true)
            clock.advance(1)
            #expect(model.reachedGoal && model.completed == [topic])
            if topic == .carry { #expect(model.desktop.written == SampleDesktop.selection) }
            else { #expect(model.desktop.pressed == "搜索") }
        }
    }

    @Test func pauseBeforeSwitchPreventsLateSpeechAndResumeContinues() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.start()
        clock.advance(0.9)
        model.pause()
        clock.advance(5)
        #expect(model.paused && model.desktop.front == SampleDesktop.browser)
        model.resume()
        clock.advance(9)
        #expect(model.reachedGoal && model.desktop.front == SampleDesktop.calendar)
    }

    @Test func canTakeOverDuringAReplayAndNeverGetItsTail() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.tab)
        model.start()
        clock.advance(3.6)
        #expect(model.desktop.tab == "项目看板" && !model.desktop.lower)
        model.edit("切到 AGY")
        #expect(model.paused)
        model.submit()
        clock.advance(12)
        #expect(model.desktop.front == SampleDesktop.editor && !model.desktop.lower)
        #expect(model.desktop.written.isEmpty && model.completed.isEmpty)
        model.edit("你能做那些事情")
        model.submit()
        #expect(model.session.hint == .explore && model.desktop.front == SampleDesktop.editor)
    }

    @Test func resumeBetweenSentencesDoesNotReplayTheFirstAction() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.tab)
        model.start()
        clock.advance(3.4)
        model.pause()
        clock.advance(5)
        #expect(model.desktop.tab == "项目看板" && !model.desktop.lower)
        model.resume()
        clock.advance(5)
        #expect(model.reachedGoal && model.desktop.lower)
        #expect(model.session.items.filter { $0.step == .browserTab("项目看板") && $0.state == .done }.count == 1)
    }

    @Test func stopHeldWorkAndForgetPreviousApprovals() throws {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.carry)
        model.start()
        clock.advance(4)
        let old = try #require(model.review)
        model.answer(old, false)
        clock.advance(1)
        #expect(model.desktop.written.isEmpty)
        model.reset()
        model.answer(old, true)
        model.start()
        clock.advance(2.3)
        model.stop()
        clock.advance(10)
        #expect(!model.busy && model.desktop.front == SampleDesktop.browser && model.session.confirm == nil)
        #expect(model.desktop.written.isEmpty && model.completed.isEmpty)
    }

    @Test func fillAndSwitchNeverOverwritePersonalWordsOrRunThem() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.fill("切到 AGY")
        clock.advance(10)
        #expect(model.draft == "切到 AGY" && model.desktop.front == SampleDesktop.browser)
        model.edit("尚未提交的自拟文字")
        model.choose(.carry)
        model.fill(TogetherGuide.carry.command)
        model.start()
        clock.advance(4)
        model.choose(.locate)
        clock.advance(20)
        #expect(model.draft == "尚未提交的自拟文字" && !model.reachedGoal)
        #expect(model.desktop.front == SampleDesktop.browser && model.desktop.written.isEmpty)
    }

    @Test func manualGuideWorksWithNoReplayAndNeverPreApprovesAPress() throws {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.locate)
        model.fill("查找 搜索")
        model.submit()
        clock.advance(0.5)
        #expect(model.desktop.highlight == "搜索")
        model.edit("点它")
        model.submit()
        clock.advance(0.5)
        let pending = try #require(model.review)
        clock.advance(Together.confirmSeconds + 1)
        model.answer(pending, true)
        #expect(model.desktop.pressed.isEmpty && !model.reachedGoal)
    }

    @Test func objectionAndOneWordFollowUpKeepTheConversation() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.start()
        clock.advance(8)
        #expect(model.reachedGoal && model.desktop.highlight == "明天")
        model.fill("换一个")
        model.submit()
        #expect(model.session.awaitingCorrection && model.replacement == "今天")
        model.fill("今天")
        #expect(model.desktop.highlight.isEmpty && model.review == nil)
        model.submit()
        clock.advance(2)
        #expect(model.desktop.highlight == "今天" && !model.session.awaitingCorrection)
        #expect(!model.reachedGoal && model.completed == [.revise])
        #expect(model.desktop.pressed.isEmpty && model.desktop.written.isEmpty)
    }

    @Test func typingAReplacementVoidsTheOldReviewAndRequiresAFreshAnswer() throws {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.edit("切到日历，点击今天")
        model.submit()
        clock.advance(4)
        let old = try #require(model.review)
        model.edit("选错了")
        #expect(model.review == nil && model.paused)
        model.answer(old, true)
        model.submit()
        #expect(model.replacement == "明天" && model.paused)
        model.fill("明天")
        model.submit()
        clock.advance(2)
        let fresh = try #require(model.review)
        model.answer(old, true)
        clock.advance(2)
        #expect(fresh != old && fresh.prompt.summary.contains("明天") && model.desktop.pressed.isEmpty)
        model.answer(fresh, true)
        clock.advance(2)
        #expect(model.desktop.pressed == "明天")
    }

    @Test func aHelpQuestionPausesAReviewAndNeverCountsAsConsent() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.carry)
        model.start()
        clock.advance(4)
        #expect(model.review != nil)
        model.edit("你能做那些事情")
        model.submit()
        #expect(model.session.hint == .explore && model.paused && model.review == nil)
        model.fill("切到 AGY")
        model.submit()
        clock.advance(8)
        #expect(model.desktop.front == SampleDesktop.editor && model.desktop.written.isEmpty && model.review == nil)
    }

    @Test func finishingALessonNeverMasksTheNextQuestionOrApplication() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.carry)
        model.start()
        clock.advance(5)
        guard let pending = model.review else { Issue.record("expected review"); return }
        model.answer(pending, true)
        clock.advance(1)
        #expect(model.reachedGoal)
        model.edit("切到 AGY")
        model.submit()
        clock.advance(1)
        #expect(!model.reachedGoal && model.desktop.front == SampleDesktop.editor)
        model.edit("你能做那些事情")
        model.submit()
        #expect(model.session.hint == .explore && !model.reachedGoal)
        #expect(model.completed.contains(.carry))
    }

    @Test func stopWhenTypingDoesNotRunThePendingSecondTurn() {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.start()
        clock.advance(3)
        model.edit("切到备忘录")
        #expect(model.paused)
        model.submit()
        clock.advance(12)
        #expect(model.desktop.front == SampleDesktop.notes && model.desktop.highlight.isEmpty)
        #expect(!model.reachedGoal && model.completed.isEmpty)
    }

    @Test func staleConfirmationFromAnotherLessonNeverApplies() throws {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.locate)
        model.start()
        clock.advance(6)
        let pending = try #require(model.review)
        model.choose(.carry)
        model.start()
        clock.advance(4)
        model.answer(pending, true)
        clock.advance(2)
        #expect(model.desktop.written.isEmpty && model.session.confirm != nil)
    }

    @Test func reviewCannotBeReusedEvenWhenTheSameSceneStartsOver() throws {
        let clock = ScriptClock()
        let model = PracticeModel(schedule: clock.schedule)
        model.choose(.carry)
        model.start()
        clock.advance(5)
        let old = try #require(model.review)
        model.reset()
        model.start()
        clock.advance(5)
        let fresh = try #require(model.review)
        #expect(old.prompt == fresh.prompt && old != fresh)
        model.answer(old, true)
        clock.advance(1)
        #expect(model.desktop.written.isEmpty && model.review == fresh)
        model.answer(fresh, true)
        clock.advance(1)
        #expect(model.desktop.written == SampleDesktop.selection)
    }

    @Test func narrationIsOptInStopsImmediatelyAndNeverSpeaksTheDraft() {
        final class Speaker: PracticeVoice {
            var played: [String] = []
            var audible = false
            func play(_ lesson: TogetherGuide, line: Int) -> Bool {
                played.append(lesson.clip(line))
                audible = true
                return true
            }
            func stop() { audible = false }
        }
        let voice = Speaker()
        let clock = ScriptClock()
        let model = PracticeModel(voice: voice, schedule: clock.schedule)
        model.start()
        clock.advance(9)
        #expect(!model.voiced && voice.played.isEmpty)
        model.toggleVoice()
        model.start()
        clock.advance(1)
        #expect(voice.audible && voice.played == [TogetherGuide.revise.clip(0)])
        model.edit("切到 AGY")
        #expect(!voice.audible && model.paused)
        model.submit()
        clock.advance(10)
        #expect(voice.played.count == 1 && model.desktop.front == SampleDesktop.editor)
        model.start()
        model.toggleVoice()
        #expect(!voice.audible && !model.voiced)
        clock.advance(10)
        #expect(voice.played.count == 2 && model.reachedGoal)
    }

}
