import Testing
@testable import FreefallCore

/// 「一起做」, one request before another, the words: plain text in, values out.
@Suite struct TogetherStackLanguageTests {
    func said(_ text: String, voice: Bool = true) -> [TogetherPhrase] {
        TogetherParser.parse(text, voice: voice).map { $0.phrase }
    }

    func back(_ text: String, voice: Bool = true) -> Bool {
        TogetherParser.scan(text, voice: voice).back
    }

    /// true: said outright ("插队"); false: "先"; nil: the sentence does not ask to go first.
    func outright(_ text: String) -> Bool? {
        TogetherParser.goesFirst(text)?.explicit
    }

    @Test func comingBackAfterwardsIsNotPartOfTheTarget() {
        let chain: [TogetherPhrase] = [.step(.switchApp("日历")), .step(.find("明天"))]
        #expect(said("先查找明天做完再回来") == [.step(.find("明天"))] && back("先查找明天做完再回来"))
        #expect(said("先查找明天，做完再回来", voice: false) == [.step(.find("明天"))])
        #expect(back("先查找明天，做完再回来", voice: false))
        #expect(said("先切到日历查找明天查完再回来") == chain && back("先切到日历查找明天查完再回来"))
        #expect(said("先切到日历，查找明天，查完再回来", voice: false) == chain)
        #expect(said("查找明天然后回到刚才的任务") == [.step(.find("明天"))] && back("查找明天然后回到刚才的任务"))
        #expect(said("查找明天，做完了回来继续", voice: false) == [.step(.find("明天"))])
        // Without those words nothing is said about coming back, and the control words are what they were.
        #expect(!back("查找今天") && !back("切到日历再查找今天"))
        #expect(said("继续") == [.resume] && said("等一下继续") == [.pause, .resume] && said("结束") == [.end])
        #expect(said("回到备忘录") == [.step(.switchApp("备忘录"))] && !back("回到备忘录"))
        // As a target the words are a target.
        #expect(said("点击返回") == [.step(.click("返回"))] && !back("点击返回"))
        #expect(said("查找做完再回来的人") == [.step(.find("做完再回来的人"))])
    }

    @Test func textAfterInputAndQuotedTargetsNeverGoFirst() {
        let literal = "先查找明天，做完再回来"
        #expect(said("输入 " + literal, voice: false) == [.step(.type(literal))])
        #expect(!back("输入 " + literal, voice: false))
        #expect(said("输入插队查找明天做完再回来") == [.step(.type("插队查找明天做完再回来"))])
        #expect(said("查找「插队，做完再回来」", voice: false) == [.step(.find("插队，做完再回来"))])
        #expect(said("查找 插队", voice: false) == [.step(.find("插队"))])
        #expect(outright("输入 " + literal) == nil)
        #expect(outright("查找 插队") == nil)
        #expect(outright("查找「先做这个」") == nil)
    }

    @Test func onlyTheHeadOfASentencePutsItFirst() {
        #expect(outright("插队 查找明天") == true)
        #expect(TogetherParser.goesFirst("插队 查找明天")?.length == 3)
        #expect(outright("帮我插个队，查找明天") == true)
        #expect(outright("先查找明天") == false)
        #expect(outright("请帮我先查找明天") == false)
        // "先停" and "先别" stop things.
        #expect(outright("先停") == nil && outright("先别点") == nil)
        #expect(outright("查找明天") == nil && outright("") == nil)
        // "先…再…" is a list in its own order.
        let list = "先切到日历，再查找今天"
        #expect(TogetherParser.listed(list, TogetherParser.parse(list, voice: false)))
        let one = "先切到日历，查找明天"
        #expect(!TogetherParser.listed(one, TogetherParser.parse(one, voice: false)))
    }
}

/// 「一起做」, tasks set aside for one that goes first. Synthetic speech, timers and results only.
@Suite struct TogetherStackTests {
    typealias Bench = TogetherBench
    let notes = TogetherBench.notes
    let calendar = TogetherBench.calendar
    let safari = TogetherBench.safari

    // MARK: - There and back

    @Test func tasksSetAsideComeBackInTurnAndAreNotStartedOver() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 今天"))
        #expect(b.s.canInterpose)
        b.send(.pause)
        #expect(b.s.canInterpose && b.s.suspendedTasks.isEmpty)
        b.send(.interpose("查找明天"))
        #expect(b.s.suspendedTasks.map { $0.label } == ["查找「今天」"] && b.s.phase == .working)
        b.send(.interpose("查找周报"))
        #expect(b.s.suspendedTasks.map { $0.label } == ["查找「今天」", "查找「明天」"])
        let ids = b.s.suspendedTasks.map { $0.id }
        #expect(ids.count == 2 && ids[0] != ids[1])
        #expect(b.ran.map { $0.step } == [.find("今天"), .find("明天"), .find("周报")])
        #expect(b.ran.allSatisfy { $0.resumeID == nil } && b.s.goal == "查找周报")
        // 周报 is found: 明天 is looked for again, under a new generation, and says which task it is.
        b.send(.result(b.ran[2], .found("文字「周报」")))
        #expect(b.ran.count == 4 && b.ran[3].step == .find("明天") && b.ran[3].stage == .probe)
        #expect(b.ran[3].resumeID == ids[1] && b.ran[3].generation > b.ran[2].generation)
        #expect(b.s.suspendedTasks.map { $0.id } == [ids[0]] && b.s.goal == "查找明天")
        // The looks that were cut off report late. They are nobody's.
        b.send(.result(b.ran[0], .found("文字「今天」")))
        b.send(.result(b.ran[1], .failed("旧的结果")))
        #expect(b.ran.count == 4 && b.s.phase == .working)
        b.send(.result(b.ran[3], .found("文字「明天」")))
        #expect(b.ran.count == 5 && b.ran[4].step == .find("今天") && b.ran[4].resumeID == ids[0])
        #expect(b.ran[4].id == b.ran[0].id && b.s.suspendedTasks.isEmpty && b.s.goal == "查找 今天")
        b.send(.result(b.ran[4], .found("文字「今天」")))
        #expect(b.s.items.map { $0.step } == [.find("周报"), .find("明天"), .find("今天")])
        #expect(b.states == [.done, .done, .done] && b.s.phase == .idle && b.ran.count == 5)
        // What is done is not a task, and "它" is what the first request found.
        #expect(!b.s.canInterpose && b.s.found?.text == "今天")
        // Its words can still be corrected: its own target, not one of the tasks that went first.
        b.answer = Bench.agree
        b.send(.typed("改成后天"))
        #expect(b.ran.count == 6 && b.ran[5].step == .find("后天") && b.ran[5].resumeID == nil)
        #expect(b.s.items.filter { $0.step == .find("明天") || $0.step == .find("周报") }.count == 2)
    }

    @Test func aTaskAcrossAppsGoesOnWithOnlyWhatIsLeft() throws {
        var b = Bench.operating()
        b.answer = { job in
            if job.step == .find("今天") || job.step == .find("明天") { return nil }
            return Bench.agree(job)
        }
        b.send(.typed("切到 日历，查找 今天，然后点它"))
        #expect(b.brief == ["probe 切到「日历」", "commit 切到「日历」", "probe 查找「今天」"] && b.s.phase == .working)
        // Typed in plain words, with another app of its own.
        b.send(.typed("先切到备忘录，查找 明天，做完再回来"))
        let task = try #require(b.s.suspendedTasks.first)
        #expect(b.s.suspendedTasks.count == 1 && task.label == "查找「今天」" && task.app == calendar)
        #expect(Array(b.brief.suffix(3)) == ["probe 切到「备忘录」", "commit 切到「备忘录」", "probe 查找「明天」"])
        #expect(b.s.context == notes && b.ran.last?.app == notes && b.s.goal.contains("明天"))
        // Done there: back in 日历, with the look that was cut off. The switch is not made again.
        let there = try #require(b.ran.last)
        b.send(.result(there, .found("按钮「明天」")))
        let again = try #require(b.ran.last)
        #expect(again.step == .find("今天") && again.stage == .probe && again.app == calendar && again.resumeID == task.id)
        #expect(b.s.suspendedTasks.isEmpty && b.s.context == calendar && b.s.found == nil)
        #expect(b.commits.filter { $0.step == .switchApp("日历") }.count == 1)
        #expect(b.s.goal == "切到 日历，查找 今天，然后点它")
        // "它" is what this task finds, and the click it had not reached is asked about.
        b.answer = Bench.agree
        b.send(.result(again, .found("按钮「今天」")))
        let request = try #require(b.s.confirm)
        #expect(request.summary == "在「日历」点击「今天」" && b.ran.last?.resumeID == nil)
        #expect(!b.commits.contains { $0.step == .click("今天") || $0.step == .click("明天") })
        b.send(.confirm(generation: request.generation, id: request.id, approved: true))
        #expect(b.commits.last?.step == .click("今天") && b.commits.last?.app == calendar && b.s.phase == .idle)
    }

    @Test func carriedTextWaitsWithItsTaskAndIsAskedAboutAgain() throws {
        var b = Bench()
        b.send(.front(safari))
        b.send(.setMode(.operate))
        b.send(.typed("把选中的文字输入到备忘录"))
        let first = try #require(b.s.confirm)
        #expect(first.summary == "在「备忘录」输入“选中的字”")
        b.answer = { job in job.step == .find("明天") ? nil : Bench.agree(job) }
        let out = b.send(.typed("先查找 明天，做完再回来"))
        // The question is withdrawn with its generation, and the text is not shown or handed on.
        #expect(out.contains(.dismissConfirm) && out.contains(.cancel(generation: b.s.generation)) && b.s.confirm == nil)
        let task = try #require(b.s.suspendedTasks.first)
        #expect(task.label == "摘录文字" && task.app == notes && b.s.carried == nil)
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        b.send(.timer(.confirm(generation: first.generation, id: first.id)))
        #expect(!b.commits.contains { $0.step == .type("选中的字") } && b.s.suspendedTasks.count == 1)
        // Back: the field is found again and the text is asked about again. Nothing is read twice.
        let look = try #require(b.ran.last)
        b.send(.result(look, .found("按钮「明天」")))
        let second = try #require(b.s.confirm)
        #expect(second.summary == first.summary && second.generation > first.generation)
        #expect(b.ran.last?.step == .type("选中的字") && b.ran.last?.stage == .probe && b.ran.last?.resumeID == task.id)
        #expect(b.ran.filter { $0.step == .grab }.count == 1 && b.commits.map { $0.step } == [.switchApp("备忘录")])
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.s.confirm == second && b.commits.count == 1)
        b.send(.confirm(generation: second.generation, id: second.id, approved: true))
        #expect(b.commits.last?.step == .type("选中的字") && b.commits.last?.app == notes)
        // Typed text is never part of the label either.
        var t = Bench.operating()
        t.send(.typed("输入 机密内容"))
        t.answer = { _ in nil }
        t.send(.interpose("查找 明天"))
        #expect(t.s.suspendedTasks.map { $0.label } == ["输入文字"])
    }

    // MARK: - Only a task that finishes hands back

    @Test func aTaskThatFailsOrIsCancelledLeavesTheOneUnderItWaiting() throws {
        // It fails.
        var b = Bench()
        b.answer = { job in
            if job.step == .find("今天") { return nil }
            if job.step == .find("周报") { return .failed("没有找到「周报」。") }
            return Bench.agree(job)
        }
        b.send(.typed("查找 今天"))
        b.send(.interpose("查找 周报"))
        #expect(b.s.suspendedTasks.count == 1 && b.s.phase == .paused && b.ran.count == 2)
        #expect(b.s.status.hasPrefix("没有找到「周报」。") && b.s.status.contains("继续"))
        // Words that ask for nothing do not bring it back either.
        b.send(.typed("天气"))
        #expect(b.s.suspendedTasks.count == 1 && b.ran.count == 2)
        b.send(.resume)
        #expect(b.ran.count == 3 && b.ran[2].step == .find("今天") && b.ran[2].resumeID != nil && b.s.suspendedTasks.isEmpty)
        // It is cancelled.
        var c = Bench()
        c.answer = { _ in nil }
        c.send(.typed("查找 今天"))
        c.send(.interpose("查找 明天"))
        c.send(.typed("取消"))
        #expect(c.states == [.dropped] && c.s.suspendedTasks.count == 1 && c.s.phase == .paused && c.ran.count == 2)
        c.send(.resume)
        #expect(c.ran.count == 3 && c.ran[2].step == .find("今天") && c.states == [.dropped, .probing])
        // Its click is declined, or never answered.
        for answered in [true, false] {
            var d = Bench.operating()
            d.answer = { job in job.step == .find("今天") ? nil : Bench.agree(job) }
            d.send(.typed("查找 今天"))
            d.send(.interpose("点击 搜索"))
            let request = try #require(d.s.confirm)
            if answered {
                d.send(.confirm(generation: request.generation, id: request.id, approved: false))
            } else {
                d.send(.timer(.confirm(generation: request.generation, id: request.id)))
            }
            #expect(d.s.suspendedTasks.count == 1 && d.s.phase == .paused && d.ran.count == 2 && d.commits.isEmpty, "\(answered)")
            d.send(.resume)
            #expect(d.ran.count == 3 && d.ran[2].step == .find("今天") && d.ran[2].app == notes, "\(answered)")
        }
    }

    @Test func onceWhatWentFirstStopsShortOnlyBeingAskedBringsTheTaskBack() throws {
        for how in ["declined", "unanswered", "cancelled", "failed"] {
            var b = Bench.operating()
            b.answer = { job in job.step == .find("缺") ? .failed("没有找到。") : Bench.agree(job) }
            b.send(.typed("点击 搜索"))
            _ = try #require(b.s.confirm)
            if how == "failed" {
                b.send(.interpose("切到 日历，查找 缺"))
            } else {
                b.send(.interpose("切到 日历，点击 明天"))
                let asked = try #require(b.s.confirm)
                switch how {
                case "declined": b.send(.confirm(generation: asked.generation, id: asked.id, approved: false))
                case "unanswered": b.send(.timer(.confirm(generation: asked.generation, id: asked.id)))
                default: b.send(.typed("取消"))
                }
            }
            #expect(b.s.suspendedTasks.count == 1 && b.s.phase == .paused && b.s.confirm == nil, "\(how)")
            // Something else is asked for and works. That does not hand back: the result is
            // said, with how to get to the task that waits.
            let ran = b.ran.count
            b.send(.typed("查找 明天"))
            #expect(b.ran.count == ran + 1 && b.ran.last?.step == .find("明天") && b.ran.last?.app == calendar, "\(how)")
            #expect(b.s.suspendedTasks.count == 1 && b.s.phase == .paused && b.s.context == calendar, "\(how)")
            #expect(b.s.status == "找到按钮「明天」。说“继续”回到上一件：点击「搜索」。", "\(how)")
            // Nothing is there to approve, and "确认" brings nothing back either.
            b.send(.typed("确认"))
            #expect(b.s.confirm == nil && b.s.suspendedTasks.count == 1 && b.ran.count == ran + 1, "\(how)")
            #expect(b.commits.map { $0.step } == [.switchApp("日历")], "\(how)")
            // Asked, by the button or in words: the click is found again and asked about again.
            if how == "failed" { b.send(.typed("继续")) } else { b.send(.resume) }
            let again = try #require(b.s.confirm)
            #expect(again.summary == "在「备忘录」点击「搜索」" && b.s.suspendedTasks.isEmpty, "\(how)")
            #expect(b.ran.last?.resumeID != nil && b.commits.map { $0.step } == [.switchApp("日历")], "\(how)")
        }
        // A task set aside later, above the one that must be asked for, still comes back by
        // itself. When it is done, the one under it still waits.
        var n = Bench()
        n.answer = { job in
            if job.step == .find("缺") { return .failed("没有找到。") }
            if job.step == .find("甲") || job.step == .find("今天") { return nil }
            return Bench.agree(job)
        }
        n.send(.typed("查找 今天"))
        n.send(.interpose("查找 缺"))
        n.send(.typed("查找 甲"))
        n.send(.interpose("查找 乙"))
        let back = try #require(n.ran.last)
        #expect(n.ran.count == 5 && back.step == .find("甲") && back.resumeID != nil)
        #expect(n.s.suspendedTasks.map { $0.label } == ["查找「今天」"] && n.s.phase == .working)
        n.send(.result(back, .found("文字「甲」")))
        #expect(n.ran.count == 5 && n.s.suspendedTasks.count == 1 && n.s.phase == .paused)
        #expect(n.s.status == "找到文字「甲」。说“继续”回到上一件：查找「今天」。")
        n.send(.resume)
        #expect(n.ran.count == 6 && n.ran[5].step == .find("今天") && n.s.suspendedTasks.isEmpty)
        // Forgetting the task that must be asked for leaves the one under it to be asked for.
        var d = Bench()
        d.answer = { job in
            if job.step == .find("缺") { return .failed("没有找到。") }
            return job.step == .find("明天") ? Bench.agree(job) : nil
        }
        d.send(.typed("查找 今天"))
        d.send(.interpose("查找 昨天"))
        d.send(.interpose("查找 缺"))
        let top = try #require(d.s.suspendedTasks.last)
        d.send(.discardSuspended(id: top.id))
        d.send(.typed("查找 明天"))
        #expect(d.ran.count == 4 && d.s.suspendedTasks.map { $0.label } == ["查找「今天」"] && d.s.phase == .paused)
        d.send(.resume)
        #expect(d.ran.count == 5 && d.ran[4].step == .find("今天") && d.s.suspendedTasks.isEmpty)
    }

    @Test func aPausedTaskGoesOnItselfAndATakeoverNeverHandsBack() throws {
        // "继续" after a pause is for the task in hand, not the one under it.
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 今天"))
        b.send(.interpose("查找 明天"))
        b.send(.pause)
        #expect(b.s.phase == .paused && b.s.suspendedTasks.count == 1)
        b.send(.resume)
        #expect(b.ran.count == 3 && b.ran[2].step == .find("明天") && b.ran[2].resumeID == nil && b.s.suspendedTasks.count == 1)
        // While it is under way "继续" has nothing to do.
        b.send(.resume)
        #expect(b.ran.count == 3 && b.s.suspendedTasks.count == 1 && b.s.phase == .working)
        // Once it is done after that, the task under it comes back.
        b.send(.result(b.ran[2], .found("文字「明天」")))
        #expect(b.ran.count == 4 && b.ran[3].step == .find("今天") && b.s.suspendedTasks.isEmpty)
        // The user takes over during a scroll that then reports it had happened.
        var u = Bench.operating()
        u.answer = { job in (job.stage == .commit || job.step == .find("今天")) ? nil : Bench.agree(job) }
        u.send(.typed("查找 今天"))
        u.send(.interpose("向下滚动"))
        let scroll = try #require(u.commits.first)
        u.send(.userInput)
        u.send(.result(scroll, .done("已向下滚动。")))
        #expect(u.states == [.done] && u.s.suspendedTasks.count == 1 && u.s.phase == .paused && u.ran.count == 2)
        // Nothing said or timed afterwards takes the screen back.
        u.send(.typed("天气"))
        u.send(.timer(.settled(u.s.version)))
        #expect(u.s.suspendedTasks.count == 1 && u.ran.count == 2)
        u.send(.resume)
        #expect(u.ran.count == 3 && u.ran[2].step == .find("今天") && u.commits.count == 1)
        // Another app in front pauses the task in hand; the one under it stays where it is.
        var f = Bench.operating()
        f.answer = { _ in nil }
        f.send(.typed("查找 今天"))
        f.send(.interpose("查找 明天"))
        f.send(.front(calendar))
        #expect(f.s.phase == .paused && f.states == [.held] && f.s.suspendedTasks.count == 1 && f.ran.count == 2)
    }

    @Test func aTaskCanBeForgottenWithoutDisturbingTheOneUnderWay() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 今天"))
        b.send(.interpose("查找 明天"))
        b.send(.interpose("查找 周报"))
        let ids = b.s.suspendedTasks.map { $0.id }
        let generation = b.s.generation
        let out = b.send(.discardSuspended(id: ids[1]))
        #expect(out.isEmpty && b.s.suspendedTasks.map { $0.id } == [ids[0]])
        #expect(b.s.phase == .working && b.s.generation == generation && b.ran.count == 3)
        // An id that is not there, or not any more, changes nothing.
        b.send(.discardSuspended(id: ids[1]))
        b.send(.discardSuspended(id: 99))
        #expect(b.s.suspendedTasks.map { $0.id } == [ids[0]] && b.s.phase == .working)
        // 周报 is done: straight back to 今天. 明天 is never looked for again.
        b.send(.result(b.ran[2], .found("文字「周报」")))
        #expect(b.ran.count == 4 && b.ran[3].step == .find("今天") && b.ran[3].resumeID == ids[0])
        #expect(b.s.suspendedTasks.isEmpty && !b.s.items.contains { $0.step == .find("明天") })
        // An id is never used twice.
        b.send(.interpose("查找 月报"))
        let next = b.s.suspendedTasks.map { $0.id }
        #expect(next.count == 1 && !ids.contains(next[0]))
        // Forgetting the last one leaves the task in hand with nothing under it.
        b.send(.discardSuspended(id: next[0]))
        b.send(.result(b.ran[4], .found("文字「月报」")))
        #expect(b.ran.count == 5 && b.s.phase == .idle && b.s.suspendedTasks.isEmpty)
    }

    @Test func forgettingTheTaskToGoBackToTakesTheOfferToGoBackWithIt() throws {
        // Two tasks wait, and what went first fails with something to do about it.
        func stuck() -> Bench {
            var b = Bench.operating()
            b.answer = { job in
                if job.step == .find("缺一") { return .failed("没有找到「缺一」。", recovery: .checkScreen) }
                return Bench.agree(job)
            }
            b.send(.typed("点击 搜索"))
            b.send(.interpose("点击 设置"))
            b.send(.interpose("查找 缺一"))
            return b
        }
        var b = stuck()
        let ids = b.s.suspendedTasks.map { $0.id }
        let generation = b.s.generation
        #expect(ids.count == 2 && b.s.phase == .paused && b.states == [.failed] && b.ran.count == 3)
        #expect(b.s.status == "没有找到「缺一」。说“继续”回到上一件：点击「设置」。" && b.s.hint == .checkScreen)
        // The nearest one is forgotten: the offer names the one under it. The reason stays.
        let first = b.send(.discardSuspended(id: ids[1]))
        #expect(first.isEmpty && b.s.suspendedTasks.map { $0.id } == [ids[0]] && b.s.phase == .paused)
        #expect(b.s.status == "没有找到「缺一」。说“继续”回到上一件：点击「搜索」。" && b.s.hint == .checkScreen)
        // The last one is forgotten: there is nothing to go back to, and nothing says there is.
        let last = b.send(.discardSuspended(id: ids[0]))
        #expect(last.isEmpty && b.s.suspendedTasks.isEmpty && b.s.phase == .idle && !b.s.canInterpose)
        #expect(b.s.status == "没有找到「缺一」。" && b.s.hint == .checkScreen)
        b.send(.discardSuspended(id: ids[0]))
        #expect(b.s.status == "没有找到「缺一」。" && b.s.hint == .checkScreen)
        // "继续" has nothing to go on with: no task comes back and the step that failed is not tried again.
        b.send(.resume)
        #expect(b.ran.count == 3 && b.states == [.failed] && b.s.confirm == nil && b.commits.isEmpty)
        #expect(b.s.generation == generation && b.s.phase == .idle && !b.s.status.contains("上一件"))
        // One further down is forgotten: the offer already names the right one and is not touched.
        var c = stuck()
        let waiting = c.s.suspendedTasks.map { $0.id }
        let said = c.s.status
        c.send(.discardSuspended(id: waiting[0]))
        #expect(c.s.status == said && c.s.hint == .checkScreen && c.s.phase == .paused && c.ran.count == 3)
        c.send(.resume)
        #expect(c.s.suspendedTasks.isEmpty && c.s.confirm?.summary == "在「备忘录」点击「设置」")
        #expect(c.ran.count == 4 && c.ran[3].step == .click("设置") && c.ran[3].resumeID == waiting[1])
        #expect(c.states == [.failed, .confirming] && c.commits.isEmpty)
        // After "取消" it is the same.
        var k = Bench()
        k.answer = { _ in nil }
        k.send(.typed("查找 今天"))
        k.send(.interpose("查找 明天"))
        k.send(.typed("取消"))
        #expect(k.s.status == "已取消。说“继续”回到上一件：查找「今天」。" && k.s.phase == .paused)
        let only = try #require(k.s.suspendedTasks.first)
        k.send(.discardSuspended(id: only.id))
        #expect(k.s.status == "已取消。" && k.s.phase == .idle)
        k.send(.resume)
        #expect(k.ran.count == 2 && k.states == [.dropped])
        // While what went first is under way, it is no longer said to hand back.
        var w = Bench()
        w.answer = { _ in nil }
        w.send(.typed("查找 今天"))
        w.send(.interpose("查找 明天"))
        w.send(.resume)
        #expect(w.s.status == TogetherSession.returnsItself && w.s.phase == .working)
        let under = try #require(w.s.suspendedTasks.first)
        w.send(.discardSuspended(id: under.id))
        #expect(w.s.status == TogetherSession.nothingWaits && w.s.phase == .working && w.ran.count == 2)
        w.send(.result(w.ran[1], .found("文字「明天」")))
        #expect(w.ran.count == 2 && w.states == [.done] && w.s.phase == .idle)
    }

    // MARK: - Stopping

    @Test func stoppingForgetsEveryTaskAndNothingStartsAgain() {
        func stacked(operate: Bool) -> Bench {
            var b = operate ? Bench.operating() : Bench()
            b.answer = { _ in nil }
            b.send(.typed("把选中的文字输入到备忘录"))
            b.send(.interpose("查找 明天"))
            b.send(.interpose("查找 周报"))
            return b
        }
        let events: [TogetherSession.Event] = [.stop, .escapeTwice, .end, .setMode(.preview), .typed("停止")]
        for event in events {
            var b = stacked(operate: true)
            #expect(b.s.suspendedTasks.count == 2 && b.ran.count == 3, "\(event)")
            let before = b.s.generation
            b.send(event)
            #expect(b.s.suspendedTasks.isEmpty && b.s.generation > before && b.s.confirm == nil, "\(event)")
            #expect(b.s.phase == .idle || b.s.phase == .ended, "\(event)")
            // No "继续", late result or old timer brings anything back.
            b.send(.resume)
            b.send(.typed("继续"))
            for job in b.ran { b.send(.result(job, .selection("选中的字"))) }
            #expect(b.ran.count == 3 && b.commits.isEmpty && b.s.carried == nil && !b.s.canInterpose, "\(event)")
        }
        // Operate mode nobody uses is given back, with every task that waited.
        var idle = Bench.operating()
        idle.answer = { job in job.step == .find("今天") ? nil : .failed("没有找到。") }
        idle.send(.typed("查找 今天"))
        idle.send(.interpose("查找 周报"))
        #expect(idle.s.suspendedTasks.count == 1 && idle.s.phase == .paused)
        let out = idle.send(.timer(.operateIdle(idle.s.activity)))
        #expect(out.contains(.mode(.preview)) && idle.s.suspendedTasks.isEmpty && idle.s.phase == .idle)
        idle.send(.resume)
        #expect(idle.ran.count == 2)
        // Turning operate mode on forgets them as well.
        var p = stacked(operate: false)
        p.send(.setMode(.operate))
        p.send(.resume)
        #expect(p.s.suspendedTasks.isEmpty && p.ran.count == 3)
    }

    @Test func noMoreThanFiveTasksWaitAndTheOldestIsNotPushedOut() {
        #expect(TogetherSession.maxSuspended == 5)
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 第0件"))
        for n in 1...TogetherSession.maxSuspended { b.send(.interpose("查找 第\(n)件")) }
        let waiting = b.s.suspendedTasks
        #expect(waiting.count == 5 && waiting.first?.label == "查找「第0件」" && b.ran.count == 6)
        #expect(Set(waiting.map { $0.id }).count == 5)
        // One more is refused, said or pressed. What is under way goes on, and nothing is dropped.
        let generation = b.s.generation
        b.send(.interpose("查找 多余"))
        #expect(b.s.suspendedTasks == waiting && b.ran.count == 6 && b.s.phase == .working && b.s.status.contains("5"))
        b.send(.typed("先查找 多余，做完再回来"))
        b.send(.typed("插队 查找 多余"))
        #expect(b.s.suspendedTasks == waiting && b.ran.count == 6 && b.s.generation == generation)
        #expect(b.s.items.map { $0.step } == [.find("第5件")] && b.states == [.probing])
        // They still come back in turn.
        b.send(.result(b.ran[5], .found("文字")))
        #expect(b.ran.count == 7 && b.ran[6].step == .find("第4件") && b.s.suspendedTasks.count == 4)
    }

    // MARK: - What may have happened

    @Test func aStepThatMayHaveHappenedIsNotDoneAgainWithoutBeingAsked() throws {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("向下滚动"))
        let scroll = try #require(b.commits.first)
        // The task that goes first finishes at once. The scroll never said whether it happened.
        b.send(.interpose("查找 明天"))
        #expect(b.s.suspendedTasks.isEmpty && b.s.phase == .paused && b.commits.count == 1)
        #expect(b.states == [.done, .held] && b.s.status.contains("核对"))
        // Only "继续" scrolls again, as the task that came back.
        b.send(.resume)
        #expect(b.commits.count == 2 && b.commits[1].step == .scroll(up: false) && b.commits[1].generation > scroll.generation)
        #expect(b.commits[1].resumeID != nil && b.commits[1].app == notes)
        // The scroll reports while its task waits: it is done, and coming back does not repeat it.
        var c = Bench.operating()
        c.answer = { job in (job.stage == .commit || job.step == .find("明天")) ? nil : Bench.agree(job) }
        c.send(.typed("向下滚动"))
        let first = try #require(c.commits.first)
        c.send(.interpose("查找 明天"))
        c.send(.result(first, .done("已向下滚动。")))
        #expect(c.s.suspendedTasks.count == 1 && c.s.phase == .working && c.s.items.map { $0.step } == [.find("明天")])
        let look = try #require(c.ran.last)
        c.send(.result(look, .found("按钮「明天」")))
        #expect(c.s.suspendedTasks.isEmpty && c.states == [.done, .done] && c.s.phase == .idle)
        c.send(.resume)
        #expect(c.commits.count == 1)
        // A click that was already approved is asked about again, never clicked on the old answer.
        var k = Bench.operating()
        k.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        k.send(.typed("点击 搜索"))
        let asked = try #require(k.s.confirm)
        k.send(.confirm(generation: asked.generation, id: asked.id, approved: true))
        #expect(k.commits.count == 1 && k.s.phase == .working)
        k.send(.interpose("查找 明天"))
        #expect(k.s.phase == .paused && k.s.confirm == nil && k.commits.count == 1)
        k.send(.resume)
        let again = try #require(k.s.confirm)
        #expect(again.generation > asked.generation && k.commits.count == 1)
        #expect(k.ran.last?.step == .click("搜索") && k.ran.last?.stage == .probe && k.ran.last?.resumeID != nil)
    }

    @Test func anObjectionThatWasNotAnsweredIsStillOpenWhenTheTaskComesBack() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        _ = try #require(b.s.confirm)
        b.send(.typed("不对"))
        #expect(b.s.awaitingCorrection && b.s.phase == .paused)
        // The request that goes first is not taken for the new target.
        b.send(.interpose("查找 明天"))
        #expect(b.ran.map { $0.step } == [.click("搜索"), .find("明天")])
        // Back, and still waiting for it: the click on 搜索 is not looked for again.
        #expect(b.s.suspendedTasks.isEmpty && b.s.awaitingCorrection && b.s.phase == .paused && b.s.confirm == nil)
        #expect(b.s.status.hasSuffix(TogetherSession.askWhat) && b.ran.count == 2)
        b.send(.typed("设置"))
        #expect(b.ran.last?.step == .click("设置") && b.ran.last?.resumeID != nil)
        #expect(b.s.confirm?.summary == "在「备忘录」点击「设置」" && b.commits.isEmpty)
    }

    @Test func aCorrectedLookOfATaskThatCameBackSaysSoBeforeItLooks() throws {
        func waiting() -> Bench {
            var b = Bench.operating()
            b.send(.typed("查找 搜索，然后点它"))
            b.send(.typed("选错了"))
            b.send(.interpose("切到 日历，查找 明天"))
            return b
        }
        var b = waiting()
        #expect(b.s.suspendedTasks.isEmpty && b.s.awaitingCorrection && b.s.phase == .paused && b.s.confirm == nil)
        #expect(b.ran.count == 5 && b.ran.allSatisfy { $0.resumeID == nil })
        // The answer replaces the look that was done. The new look is the first job of the task
        // that came back, so it is the one that says so: nothing is looked for before the check.
        b.answer = { job in job.step == .find("设置") ? nil : Bench.agree(job) }
        b.send(.typed("设置"))
        let look = try #require(b.ran.last)
        #expect(b.ran.count == 6 && look.step == .find("设置") && look.stage == .probe)
        #expect(look.app == notes && look.resumeID != nil && b.s.phase == .working)
        // The click that follows is asked about again, and need not say it a second time.
        b.answer = Bench.agree
        b.send(.result(look, .found("按钮「设置」")))
        let request = try #require(b.s.confirm)
        #expect(request.summary == "在「备忘录」点击「设置」" && b.commits.map { $0.step } == [.switchApp("日历")])
        #expect(b.ran.count == 7 && b.ran[6].step == .click("设置") && b.ran[6].resumeID == nil)
        // A new request takes the place of what waited. It is not that task, and says nothing.
        var r = waiting()
        r.send(.typed("查找 设置"))
        #expect(r.ran.count == 6 && r.ran[5].step == .find("设置") && r.ran[5].resumeID == nil && r.s.confirm == nil)
        // Neither does a correction of the new request.
        r.send(.typed("改成历史"))
        #expect(r.ran.count == 7 && r.ran[6].step == .find("历史") && r.ran.allSatisfy { $0.resumeID == nil })
    }

    // MARK: - Each task keeps its own words

    @Test func aCorrectionNeverReachesAnotherTask() {
        var b = Bench()
        b.answer = { job in
            if job.step == .find("今天") || job.step == .find("明天") { return nil }
            return Bench.agree(job)
        }
        b.send(.front(safari))
        b.send(.typed("切到 日历，查找 今天"))
        b.send(.interpose("查找 明天"))
        #expect(b.ran.count == 3 && b.ran[2].app == calendar)
        // 今天 belongs to the task that waits: nothing is changed, here or there.
        b.send(.typed("不是今天，改成后天"))
        #expect(b.s.suspendedTasks.first?.items.map { $0.step } == [.find("今天")])
        #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("明天")] && b.s.status.contains("今天"))
        #expect(b.ran.count == 3 && b.s.phase == .paused)
        b.send(.resume)
        #expect(b.ran.count == 4 && b.ran[3].step == .find("明天"))
        b.send(.result(b.ran[3], .found("按钮「明天」")))
        // Back with its own "它" (it had found nothing yet), in its own app.
        #expect(b.ran.count == 5 && b.ran[4].step == .find("今天") && b.ran[4].app == calendar && b.s.found == nil)
        // Now the same words change its target, and 明天 is not touched.
        b.send(.typed("改成后天"))
        #expect(b.ran.count == 6 && b.ran[5].step == .find("后天") && b.ran[5].app == calendar && b.ran[5].resumeID == nil)
        #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("明天"), .find("后天")])
    }

    @Test func whatOneTaskFoundIsNotTheOtherTasksIt() {
        var b = Bench()
        b.answer = { job in job.step == .find("项目") ? nil : Bench.agree(job) }
        b.send(.typed("查找 今天"))
        b.send(.typed("查找 项目"))
        #expect(b.s.found?.text == "今天" && b.ran.count == 2)
        // "它" of the task that waits is not there for the one that goes first.
        b.send(.interpose("点它"))
        #expect(b.s.items.last?.state == .failed && b.ran.count == 2 && b.s.found == nil)
        #expect(b.s.suspendedTasks.count == 1 && b.s.phase == .paused)
        b.send(.resume)
        #expect(b.s.found?.text == "今天" && b.ran.count == 3 && b.ran[2].step == .find("项目"))
    }

    @Test func comingBackIsNotTakenForTheUserLeaving() throws {
        var b = Bench.operating()
        b.answer = { job in job.step == .find("今天") ? nil : Bench.agree(job) }
        b.send(.typed("查找 今天"))
        b.send(.interpose("切到 日历"))
        let job = try #require(b.ran.last)
        #expect(job.step == .find("今天") && job.app == notes && job.resumeID != nil)
        #expect(b.s.context == notes && b.s.suspendedTasks.isEmpty && b.s.phase == .working)
        // The notice of the switch that went first arrives late, then the app the runner brought back.
        b.send(.front(calendar))
        #expect(b.s.phase == .working)
        b.send(.front(notes))
        #expect(b.s.phase == .working && b.s.context == notes)
        // After that another app in front is the user leaving.
        b.send(.front(calendar))
        #expect(b.s.phase == .paused && b.s.status.contains("备忘录") && b.s.context == notes)
    }

    @Test func aThirdAppInFrontWhileATaskComesBackIsTheUserLeaving() throws {
        var b = Bench.operating()
        b.answer = { job in job.step == .find("今天") ? nil : Bench.agree(job) }
        b.send(.typed("查找 今天"))
        b.send(.interpose("切到 日历，查找 明天"))
        let job = try #require(b.ran.last)
        #expect(job.step == .find("今天") && job.app == notes && job.resumeID != nil)
        #expect(b.ran.count == 5 && b.s.phase == .working && b.s.suspendedTasks.isEmpty)
        // 日历, which the finished task left, is reported late: nothing to it.
        b.send(.front(calendar))
        #expect(b.s.phase == .working)
        // Safari is neither that nor where the task is going back to. No input was seen first.
        let before = b.s.generation
        let out = b.send(.front(safari))
        #expect(out.contains(.cancel(generation: b.s.generation)) && b.s.generation > before)
        #expect(b.s.phase == .paused && b.states == [.done, .done, .held] && b.s.status.contains("备忘录"))
        #expect(b.s.context == notes && b.ran.count == 5)
        // What the look that was cut off says is not used.
        b.send(.result(job, .found("按钮「今天」")))
        #expect(b.states == [.done, .done, .held] && b.s.found == nil && b.ran.count == 5)
        // Only "继续" goes back there.
        b.send(.resume)
        #expect(b.ran.count == 6 && b.ran[5].step == .find("今天") && b.ran[5].app == notes)
        #expect(b.ran[5].generation > job.generation && b.s.phase == .working)
        // Asked to go back after a failure, nothing is expected late: any other app pauses it.
        var m = Bench.operating()
        m.answer = { job in
            if job.step == .find("今天") { return nil }
            if job.step == .find("缺") { return .failed("没有找到。") }
            return Bench.agree(job)
        }
        m.send(.typed("查找 今天"))
        m.send(.interpose("切到 日历，查找 缺"))
        #expect(m.s.suspendedTasks.count == 1 && m.s.phase == .paused && m.ran.count == 4)
        m.send(.resume)
        #expect(m.ran.count == 5 && m.ran[4].step == .find("今天") && m.ran[4].resumeID != nil && m.s.phase == .working)
        m.send(.front(safari))
        #expect(m.s.phase == .paused && m.ran.count == 5 && m.s.status.contains("备忘录"))
    }

    @Test func aTaskThatCameBackPausedKeepsItsAppAndStillGivesWayToAnotherOne() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        _ = try #require(b.s.confirm)
        b.send(.typed("不对"))
        b.send(.interpose("切到 日历"))
        // Back, and waiting to hear the new target: no job has gone out for it yet.
        #expect(b.s.suspendedTasks.isEmpty && b.s.awaitingCorrection && b.s.phase == .paused)
        #expect(b.s.context == notes && b.ran.count == 3)
        // 日历 is reported late. The task that waits is not moved there.
        let late = b.send(.front(calendar))
        #expect(late.isEmpty && b.s.context == notes && b.s.phase == .paused && b.ran.count == 3)
        // The answer gets its first job, which says which task came back.
        b.answer = { job in job.step == .click("设置") ? nil : Bench.agree(job) }
        b.send(.typed("设置"))
        let job = try #require(b.ran.last)
        #expect(job.step == .click("设置") && job.stage == .probe && job.app == notes && job.resumeID != nil)
        #expect(b.s.phase == .working)
        // By now nothing is expected late: another app is the user leaving.
        let out = b.send(.front(safari))
        #expect(out.contains(.cancel(generation: b.s.generation)) && b.s.phase == .paused && b.s.confirm == nil)
        #expect(b.s.status.contains("备忘录") && b.commits.map { $0.step } == [.switchApp("日历")])
    }

    @Test func aLongHistoryCannotLoseATaskThatWaits() {
        var b = Bench()
        b.answer = { job in job.step == .find("今天") ? nil : .failed("没有找到。") }
        b.send(.typed("查找 今天"))
        b.send(.interpose("查找 缺0"))
        for n in 1...50 { b.send(.typed("查找 缺\(n)")) }
        #expect(b.s.items.count <= Together.maxItems && b.s.suspendedTasks.count == 1 && b.ran.count == 52)
        #expect(!b.s.items.contains { $0.step == .find("今天") })
        b.send(.resume)
        #expect(b.ran.count == 53 && b.ran[52].step == .find("今天") && b.ran[52].id == b.ran[0].id)
        #expect(b.ran[52].resumeID != nil && b.s.items.last?.id == b.ran[0].id && b.s.items.count <= Together.maxItems)
    }

    // MARK: - Saying it

    @Test func onlyAWholeRequestMadeOfStepsGoesFirst() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let asked = try #require(b.s.confirm)
        for line in ["", "   ", "确认", "等一下", "继续", "取消", "不对", "天气", "查找明天，取消", "切到备忘录查找", "插队", "你能做什么"] {
            b.send(.interpose(line))
            #expect(b.s.confirm == asked && b.s.suspendedTasks.isEmpty && b.states == [.confirming], "\(line)")
            #expect(b.ran.count == 1 && b.commits.isEmpty && b.s.status == TogetherSession.askFirst, "\(line)")
        }
        // "插队" before "确认" approves nothing either.
        b.send(.typed("插队 确认"))
        b.send(.typed("插队"))
        #expect(b.s.confirm == asked && b.commits.isEmpty && b.s.suspendedTasks.isEmpty)
        // The words that put it first are not part of the request. 明天 is found at once, and the
        // click that waited for it is looked for and asked about again.
        b.send(.interpose("插队 查找 明天"))
        let again = try #require(b.s.confirm)
        #expect(again.summary == asked.summary && again.generation > asked.generation && b.s.suspendedTasks.isEmpty)
        #expect(b.ran.map { $0.step } == [.click("搜索"), .find("明天"), .click("搜索")] && b.commits.isEmpty)
        b.send(.confirm(generation: asked.generation, id: asked.id, approved: true))
        #expect(b.commits.isEmpty && b.s.confirm == again)
    }

    @Test func withNothingInHandTheSameWordsAreAnOrdinaryRequest() {
        var b = Bench()
        b.send(.typed("先查找明天，做完再回来"))
        #expect(b.s.suspendedTasks.isEmpty && b.brief == ["probe 查找「明天」"] && b.states == [.done])
        // What is done is not a task to set aside.
        b.send(.interpose("查找 周报"))
        b.send(.typed("插队 查找 月报"))
        #expect(b.s.suspendedTasks.isEmpty && b.ran.map { $0.step } == [.find("明天"), .find("周报"), .find("月报")])
        #expect(b.states == [.done, .done, .done] && b.s.phase == .idle)
    }

    @Test func aListThatBeginsWithFirstAndTextAfterInputReplaceAsBefore() {
        // "先…再…" is a new request: it takes the place of what was paused.
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 今天"))
        b.send(.pause)
        b.send(.typed("先切到日历，再查找明天"))
        #expect(b.s.suspendedTasks.isEmpty && b.states == [.dropped, .probing, .queued])
        // With the words for coming back it goes first after all.
        var c = Bench()
        c.answer = { _ in nil }
        c.send(.typed("查找 今天"))
        c.send(.typed("先切到日历，再查找明天，做完再回来"))
        #expect(c.s.suspendedTasks.map { $0.label } == ["查找「今天」"])
        #expect(c.s.items.map { $0.step } == [.switchApp("日历"), .find("明天")])
        // After "输入" the same words are text.
        var t = Bench.operating()
        t.answer = { job in job.step == .find("今天") ? nil : Bench.agree(job) }
        t.send(.typed("查找 今天"))
        t.send(.typed("输入 先查找明天，做完再回来"))
        #expect(t.s.suspendedTasks.isEmpty && t.s.items.last?.step == .type("先查找明天，做完再回来"))
        t.send(.typed("查找 插队"))
        #expect(t.s.suspendedTasks.isEmpty && t.s.items.last?.step == .find("插队"))
    }

    @Test func spokenEarlyItStopsWhatIsInHandButOnlyTheWholeRequestGoesFirst() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 今天"))
        b.send(.mic(.granted))
        let token = b.s.micToken
        let before = b.s.generation
        // The first word stops the look at once. Nothing is set aside yet.
        let early = b.send(.heard(token: token, text: "插队", isFinal: false))
        #expect(early.contains(.cancel(generation: b.s.generation)) && b.s.generation > before)
        #expect(b.s.phase == .paused && b.s.suspendedTasks.isEmpty && b.ran.count == 1)
        // The request grows: no step of it starts, however long it stands.
        b.send(.heard(token: token, text: "插队查找明", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        #expect(b.s.suspendedTasks.isEmpty && b.ran.count == 1 && b.s.items.map { $0.step } == [.find("今天")])
        // A breath after the verb is not the end of it.
        b.send(.heard(token: token, text: "插队查找", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.s.suspendedTasks.isEmpty && b.ran.count == 1 && b.s.hearing == "插队查找")
        // Whole: 今天 waits and 明天 is looked for.
        b.send(.heard(token: token, text: "插队查找明天", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.s.suspendedTasks.map { $0.label } == ["查找「今天」"] && b.ran.count == 2 && b.ran[1].step == .find("明天"))
        // The final transcript says it all again: nothing more is set aside or started.
        b.send(.heard(token: token, text: "插队查找明天", isFinal: true))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.s.suspendedTasks.count == 1 && b.ran.count == 2 && b.s.items.count == 1)
        // In one breath, with the words for coming back.
        b.send(.heard(token: b.s.micToken, text: "先查找周报做完再回来", isFinal: true))
        #expect(b.s.suspendedTasks.map { $0.label } == ["查找「今天」", "查找「明天」"])
        #expect(b.ran.count == 3 && b.ran[2].step == .find("周报") && b.s.listening)
        // Once 周报 is found, 明天 comes back by itself.
        b.send(.result(b.ran[2], .found("文字「周报」")))
        #expect(b.ran.count == 4 && b.ran[3].step == .find("明天") && b.ran[3].resumeID != nil)
    }

    @Test func aSpokenRequestToGoFirstNeverAnswersTheQuestionItInterrupts() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let asked = try #require(b.s.confirm)
        b.send(.mic(.granted))
        let token = b.s.micToken
        // Heard early: the question is withdrawn, and the old answer is worth nothing.
        let out = b.send(.heard(token: token, text: "先查找明", isFinal: false))
        #expect(out.contains(.dismissConfirm) && b.s.confirm == nil && b.s.phase == .paused && b.s.suspendedTasks.isEmpty)
        b.send(.confirm(generation: asked.generation, id: asked.id, approved: true))
        #expect(b.commits.isEmpty && b.ran.count == 1)
        // Whole: the click waits, 明天 is found, and the click is asked about again.
        b.send(.heard(token: token, text: "先查找明天查完再回来", isFinal: true))
        let again = try #require(b.s.confirm)
        #expect(again.summary == asked.summary && again.generation > asked.generation && b.s.suspendedTasks.isEmpty)
        #expect(b.ran.map { $0.step } == [.click("搜索"), .find("明天"), .click("搜索")] && b.commits.isEmpty)
        // A "确认" still being said is not consent to it.
        b.send(.heard(token: b.s.micToken, text: "确认", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        #expect(b.commits.isEmpty)
        b.send(.heard(token: b.s.micToken, text: "确认", isFinal: true))
        #expect(b.commits.map { $0.step } == [.click("搜索")])
    }
}
