import Testing
@testable import FreefallClient
@testable import FreefallCore

@Suite struct TogetherGuideTests {
    @Test func askingAboutCapabilitiesIsNotAnAction() {
        for request in ["你能做那些事情", "你能做哪些事情？", "请问，你可以帮我做什么呢", "你会干嘛", "你能做点什么",
                        "怎么用", "你有什么功能", "最佳实践", "帮助", "？", "What can you do?"] {
            let rig = TogetherRig()
            rig.runner.send(.typed(request))
            #expect(rig.s.hint == .explore && rig.s.status == TogetherGuide.answer, "\(request)")
            #expect(rig.s.items.isEmpty && rig.world.acts.isEmpty && rig.world.looks.isEmpty && rig.micTokens.isEmpty)
            #expect(rig.asked.isEmpty && rig.s.mode == .preview)
        }
        for text in ["输入 你能做什么", "查找帮助", "点击 帮助", "切到备忘录", "确认", "帮助我发送文件"] {
            #expect(!TogetherGuide.isQuestion(text))
        }
    }

    @Test func realExamplesReachTheStepsTheyTeach() {
        let samples: [TogetherGuide: [TogetherStep]] = [
            .tab: [.switchApp("浏览器"), .browserTab("项目看板")],
            .locate: [.find("搜索")],
            .carry: [.grab, .switchApp("备忘录"), .typeCarried],
            .revise: [.switchApp("日历"), .find("今天")],
            .stack: [.switchApp("浏览器"), .find("搜索")]
        ]
        for recipe in TogetherGuide.allCases {
            for voice in [false, true] {
                let parts = TogetherParser.parse(recipe.command, voice: voice).map(\.phrase)
                #expect(parts == samples[recipe]?.map { TogetherPhrase.step($0) }, "\(recipe.rawValue)")
            }
        }
        #expect(TogetherGuide.suggested(for: FakeTogetherWorld.safari) == .tab)
        #expect(TogetherGuide.suggested(for: FakeTogetherWorld.calendar) == .revise)
        #expect(TogetherGuide.suggested(for: TogetherApp(pid: 20, name: "私有会话", bundleID: "com.tencent.xinWeChat")) == .carry)
    }

    @Test func speechHelpPausesAConfirmationAndNeverApprovesIt() throws {
        let rig = TogetherRig()
        rig.world.show("搜索", in: FakeTogetherWorld.safari)
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.runner.send(.typed("点击 搜索"))
        let old = try #require(rig.s.confirm)
        rig.say("你能做那些")
        rig.say("你能做那些事情", whole: true)
        #expect(rig.s.confirm == nil && rig.s.hint == .explore && rig.s.phase == .paused)
        rig.runner.send(.confirm(generation: old.generation, id: old.id, approved: true))
        #expect(rig.world.acts.isEmpty)
        rig.runner.send(.resume)
        #expect(rig.asked.count == 2 && rig.world.acts.isEmpty)
    }

    @Test func helpReplacesAnUnfinishedLookupBeforeItTouchesTheWorld() {
        let rig = TogetherRig()
        rig.world.show("搜索", in: FakeTogetherWorld.safari)
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.deferring = true
        rig.say("查找搜索")
        rig.fire(Together.settleSeconds)
        #expect(rig.deferred.count == 1)
        rig.say("你能做那些事情", whole: true)
        rig.runDeferred()
        #expect(rig.s.hint == .explore && rig.s.items.isEmpty)
        #expect(rig.world.looks.isEmpty && rig.world.marks == 0)
    }

    @Test func suggestTheNextStepButDoNotTakeIt() {
        let rig = TogetherRig()
        rig.world.show("搜索", in: FakeTogetherWorld.safari)
        rig.operate()
        rig.runner.send(.typed(TogetherGuide.locate.command))
        #expect(rig.s.hint == .next("点它") && rig.asked.isEmpty && rig.world.acts.isEmpty)
        rig.runner.send(.front(FakeTogetherWorld.notes))
        #expect(rig.s.hint == nil)
        rig.world.browserWindows = [.window("项目看板")]
        rig.runner.send(.typed(TogetherGuide.tab.command))
        #expect(rig.s.hint == .next("向下滚动"))
        #expect(rig.world.acts == ["tab 项目看板 in Safari"])
        rig.runner.send(.stop)
        #expect(rig.s.hint == nil)
    }

    @Test func correctionRecipeWorksAndUnclearSpeechKeepsTheUserInCharge() {
        let rig = TogetherRig()
        rig.world.show("今天", in: FakeTogetherWorld.calendar)
        rig.world.show("明天", in: FakeTogetherWorld.calendar)
        rig.operate()
        rig.runner.send(.typed(TogetherGuide.revise.command))
        #expect(rig.s.hint == .next("改成明天"))
        rig.runner.send(.typed("改成明天"))
        #expect(rig.world.looks.last == "日历:明天" && rig.s.hint == .next("点它"))
        rig.runner.send(.typed("不对"))
        rig.runner.send(.typed("你能做什么"))
        #expect(rig.s.hint == .explore)
        #expect(rig.world.looks == ["日历:今天","日历:明天"])
        rig.runner.send(.typed("替我整理所有网页资料"))
        #expect(rig.s.hint == .explore && rig.world.acts == ["activate 日历"])
    }

    @Test func onlyTitleMismatchOffersToEditAndDropsLaterSteps() {
        let rig = TogetherRig()
        rig.operate()
        rig.world.browserWindows = [.window("项目看板 甲", "项目看板 乙")]
        rig.runner.send(.typed("打开 Safari 里的项目看板网页，然后输入 私有草稿"))
        #expect(rig.states == [.done, .failed, .dropped] && rig.world.acts.isEmpty)
        guard case .edit(let text) = rig.s.hint else {
            Issue.record("missing editable suggestion")
            return
        }
        #expect(!text.contains("私有"))
        #expect(TogetherParser.parse(text, voice: false).map(\.phrase) == [.step(.switchApp("Safari")), .step(.browserTab("项目看板"))])
        rig.world.browserWindows = []
        rig.runner.send(.typed(text))
        #expect(rig.s.hint == nil && rig.world.acts.isEmpty)
    }

    @Test func agySelectsOnlyARunningAppAndNeverRunsATerminalCommand() {
        let ide = TogetherApp(pid: 52, name: "Antigravity", bundleID: "com.google.antigravity")
        for text in ["切到 AGY", "打开 agy", "切换到 A G Y", "切到ＡＧＹ", "切到 Antigravity"] {
            let rig = TogetherRig()
            rig.world.apps.append(ide)
            rig.operate()
            rig.runner.send(.typed(text))
            #expect(rig.world.acts == ["activate Antigravity"] && rig.world.looks.isEmpty)
        }
        let voice = TogetherRig()
        voice.world.apps.append(ide)
        voice.operate()
        voice.runner.send(.mic(.granted))
        voice.say("切到 A G Y", whole: true)
        #expect(voice.world.acts == ["activate Antigravity"] && voice.s.context == ide)
        #expect(TogetherParser.parse("输入 AGY", voice: false).map(\.phrase) == [.step(.type("AGY"))])
        #expect(TogetherApps.resolve("AGY 项目", running: [ide]) == .none)
        let missing = TogetherRig()
        missing.world.apps.append(TogetherApp(pid: 53, name: "AGY Helper", bundleID: "test.helper"))
        missing.operate()
        missing.runner.send(.typed("切到 AGY，然后输入 范例"))
        #expect(missing.world.acts.isEmpty && missing.world.looks.isEmpty && missing.states == [.failed, .dropped])
        #expect(missing.s.status.contains("Antigravity"))
        let other = TogetherApp(pid: 54, name: "AGY", bundleID: "test.other")
        #expect(TogetherApps.resolve("AGY", running: [ide, other]) == .ambiguous([ide, other]))
    }

    @Test func redactedSharingIsNotBrowserProtection() {
        let browser = FakeTogetherWorld.safari
        let unknown = TogetherMac.protected(browser, screenAllowed: false)
        let withheld = TogetherMac.protected(browser, screenAllowed: true)
        #expect(unknown.contains("重新检测") && !unknown.contains("受保护") && !unknown.contains("Safari"))
        #expect(withheld.contains("未共享") && !withheld.contains("录制"))
    }
}
