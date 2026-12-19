import Testing
@testable import FreefallCore

private func ask(_ text: String, _ context: DeskContext = DeskContext()) -> DeskIntent {
    var dialog = DeskDialog()
    return dialog.accept(text, context: context)
}

private func refused(_ intent: DeskIntent) -> Bool {
    if case .reject = intent { return true }
    return false
}

@Suite struct DeskDialogTests {
    // MARK: The sentences of the video

    @Test func opensOneApp() {
        let cases: [(String, String)] = [
            ("打开浏览器", "浏览器"), ("打开网易云", "网易云音乐"), ("打开微信", "微信"), ("打开备忘录", "备忘录"), ("打开音乐", "音乐"),
            ("请帮我打开一下浏览器", "浏览器"), ("麻烦打开浏览器，谢谢", "浏览器"), ("打开浏览器吧。", "浏览器"), ("打开 Safari", "Safari"),
        ]
        for (said, app) in cases { #expect(ask(said) == .open(app), "\(said)") }
    }

    @Test func tabsAndOldRequestsGoBackToTogether() {
        let kept = [
            "打开浏览器的项目看板网页", "插队，切到日历，查找明天", "切到日历", "切到浏览器，查找搜索", "查找 搜索", "点它", "输入 你好",
            "不是项目，改成计划", "等一下", "继续", "把选中的文字放到备忘录",
        ]
        for said in kept { #expect(ask(said) == .together(said), "\(said)") }
    }

    @Test func scrollsAppearanceAndSummary() {
        #expect(ask("往下") == .scroll(up: false))
        #expect(ask("往上") == .scroll(up: true))
        #expect(ask("向下滚动") == .scroll(up: false))
        #expect(ask("下翻一页") == .scroll(up: false))
        #expect(ask("再往上一点") == .scroll(up: true))
        #expect(ask("切换外观") == .appearance)
        #expect(ask("切换深浅模式") == .appearance)
        #expect(refused(ask("切换到深色模式")))
        #expect(ask("概括当前页面") == .summarize)
        #expect(ask("总结当前页面") == .summarize)
        #expect(ask("总结一下当前页面") == .summarize)
    }

    @Test func music() {
        #expect(ask("播放") == .media(.play))
        #expect(ask("继续播放") == .media(.play))
        #expect(ask("上一首") == .media(.previous))
        #expect(ask("下一首") == .media(.next))
        #expect(ask("暂停音乐") == .media(.pause))
        #expect(ask("暂停音乐", DeskContext(taskActive: true)) == .media(.pause))
    }

    @Test func aLonePauseIsThePlayersOnlyWhenNothingElseCouldBeMeant() {
        #expect(ask("暂停", DeskContext(player: true)) == .media(.pause))
        #expect(ask("暂停", DeskContext(player: true, taskActive: true)) == .together("暂停"))
        #expect(ask("暂停") == .together("暂停"))
    }

    // MARK: Volume

    @Test func volumeTakesOneWholeNumber() {
        let cases: [(String, Int)] = [
            ("把音量调到百分之十", 10), ("把音量调到百分之三十", 30), ("把音量调到10%", 10), ("把音量调到0%", 0), ("把音量调到一百", 100),
            ("把音量调成30", 30), ("音量调到 45", 45), ("请把音量调到百分之百", 100), ("把音量调到五十五", 55), ("把音量调到十五", 15),
            ("把音量调到零", 0), ("将系统音量设为 ２０％", 20),
        ]
        for (said, level) in cases { #expect(ask(said) == .volume(level), "\(said)") }
    }

    @Test func volumeRefusesWhatItWouldHaveToGuess() {
        let vague = [
            "把音量调到负十", "把音量调到-10", "把音量调到三四十", "把音量调到30左右", "把音量调到30到50", "把音量调到 30 50", "把音量调到120",
            "把音量调到一百二", "把音量调到 100 分", "把音量调到30.5", "把音量调大一点", "把音量调到百分之两百",
        ]
        for said in vague { #expect(refused(ask(said)), "\(said)") }
    }

    // MARK: Network and confirmations

    @Test func theNetworkIsNeverSwitchedOrOpenedAsAnApp() {
        let asked = [
            "断开网络", "关闭Wi-Fi", "关闭 wifi", "关闭 wi fi", "断网", "把网络关掉", "打开WiFi", "打开 Wi-Fi", "请帮我打开一下 Wi-Fi",
            "打开网络", "连接无线网络", "切到 Wi-Fi", "不要关 Wi-Fi", "要不要断开网络", "网络断了吗",
        ]
        for said in asked {
            var dialog = DeskDialog()
            #expect(refused(dialog.accept(said, context: DeskContext())), "\(said)")
            #expect(dialog.pendingRecipient == nil, "\(said)")
        }
        // Dictated, it is only words.
        #expect(ask("断开网络", DeskContext(dictating: true)) == .dictate("断开网络"))
        #expect(ask("打开 Wi-Fi", DeskContext(dictating: true)) == .dictate("打开 Wi-Fi"))
        // A tab that happens to be about the network is still a tab.
        #expect(ask("打开浏览器的网络看板网页") == .together("打开浏览器的网络看板网页"))
    }

    @Test func twoConfirmationsStayApart() {
        #expect(ask("确认") == .confirm(.generic))
        #expect(ask("确认。") == .confirm(.generic))
        #expect(ask("确认发送") == .confirm(.send))
        // There is no card for the network, so nothing confirms one.
        for said in ["确认关闭", "确认断开", "确认打开", "确认断网", "确认联网"] { #expect(refused(ask(said)), "\(said)") }
    }

    @Test func nearlyAConfirmationConfirmsNothing() {
        #expect(refused(ask("确认发送吗")))
        #expect(refused(ask("确认发送然后打开浏览器")))
        #expect(refused(ask("确认一下")))
        #expect(ask("不要发") == .cancel)
        #expect(ask("输入 确认") == .together("输入 确认"))
    }

    @Test func cancelEndAndHelp() {
        #expect(ask("取消") == .cancel)
        #expect(ask("算了") == .cancel)
        #expect(ask("结束聆听") == .end)
        #expect(ask("停止聆听") == .end)
        #expect(ask("你能做什么") == .help)
        #expect(ask("你能做什么？") == .help)
    }

    @Test func whatTheRecogniserMishears() {
        #expect(ask("打开游览器") == .open("浏览器"))
        #expect(ask("打开威信") == .open("微信"))
        #expect(ask("下一手") == .media(.next))
        #expect(ask("结束零听") == .end)
    }

    // MARK: Nothing is asked for

    @Test func negationsQuestionsAndNarrationDoNothing() {
        let idle = [
            "我不想播放", "不要关 Wi-Fi", "不要给小林发微信", "别打开浏览器", "打开浏览器吗", "要不要断开网络", "他让我打开浏览器",
            "我刚才把音量调到一百了", "打开浏览器了", "今天天气不错", "帮我订一张去上海的机票",
            "打开浏览器是什么意思", "他说“打开浏览器”", "“暂停音乐”", "下一首是什么歌", "怎么把音量调到五十", "我朋友昨天说要切换外观",
        ]
        for said in idle {
            var dialog = DeskDialog()
            #expect(refused(dialog.accept(said, context: DeskContext())), "\(said)")
            #expect(dialog.pendingRecipient == nil, "\(said)")
        }
    }

    // MARK: Dictation

    @Test func dictationStartsStopsAndTakesLiterals() {
        #expect(ask("开始听写") == .dictation(true))
        #expect(ask("停止听写", DeskContext(dictating: true)) == .dictation(false))
        #expect(ask("听写 断开网络") == .dictate("断开网络"))
        #expect(ask("听写断开网络") == .dictate("断开网络"))
        #expect(ask("听写：确认") == .dictate("确认"))
        var dialog = DeskDialog()
        #expect(dialog.accept("听写 给小林发微信", context: DeskContext()) == .dictate("给小林发微信"))
        #expect(dialog.pendingRecipient == nil)
    }

    @Test func talkWhileDictatingIsText() {
        let on = DeskContext(dictating: true)
        let spoken = [
            "我来给大家展示一下", "首先，让我们断网", "他让我打开浏览器，后来我又想听音乐", "今天天气不错。", "给小林发微信的时候要注意礼貌",
            "我不想播放", "听写是个好功能", "总结一下",
        ]
        for said in spoken { #expect(ask(said, on) == .dictate(said), "\(said)") }
        #expect(ask("等一下", on) == .dictate("等一下"))
        #expect(ask("等一下", DeskContext(dictating: true, taskActive: true)) == .together("等一下"))
    }

    @Test func aWholeCommandStillActsWhileDictating() {
        let on = DeskContext(dictating: true)
        #expect(ask("打开浏览器", on) == .open("浏览器"))
        #expect(ask("下一首", on) == .media(.next))
        #expect(ask("听写：断开网络", on) == .dictate("断开网络"))
    }

    @Test func unknownTextIsNeverWrittenUnasked() {
        #expect(refused(ask("我来给大家展示一下")))
        #expect(ask("查找 什么是合同") == .together("查找 什么是合同"))
        #expect(ask("输入 你明天来吗") == .together("输入 你明天来吗"))
        #expect(ask("输入 断开网络") == .together("输入 断开网络"))
    }

    // MARK: Messages

    @Test func twoTurns() {
        var dialog = DeskDialog()
        #expect(dialog.accept("给小林发微信", context: DeskContext()) == .compose(to: "小林"))
        #expect(dialog.pendingRecipient == "小林")
        #expect(dialog.accept("测试", context: DeskContext()) == .message(to: "小林", text: "测试"))
        #expect(dialog.pendingRecipient == nil)
        #expect(refused(dialog.accept("测试", context: DeskContext())))
    }

    @Test func theWordsOfAMessageAreNeverACommand() {
        for said in ["断开网络", "把音量调到100 👍", "打开浏览器", "你能做什么"] {
            var dialog = DeskDialog()
            _ = dialog.accept("给小林发微信", context: DeskContext())
            #expect(dialog.accept(said, context: DeskContext()) == .message(to: "小林", text: said), "\(said)")
        }
        var dialog = DeskDialog()
        _ = dialog.accept("给小林发微信", context: DeskContext())
        #expect(dialog.accept("内容是确认", context: DeskContext()) == .message(to: "小林", text: "确认"))
    }

    @Test func aConfirmationIsNeverTheMessage() {
        var dialog = DeskDialog()
        _ = dialog.accept("给小林发微信", context: DeskContext())
        #expect(dialog.accept("确认发送", context: DeskContext()) == .confirm(.send))
        #expect(dialog.accept("确认", context: DeskContext()) == .confirm(.generic))
        #expect(dialog.pendingRecipient == "小林")
        #expect(dialog.accept("取消", context: DeskContext()) == .cancel)
        #expect(dialog.pendingRecipient == nil)
    }

    @Test func choosingAgainAndClearing() {
        var dialog = DeskDialog()
        _ = dialog.accept("给小林发微信", context: DeskContext())
        #expect(dialog.accept("给小周发微信", context: DeskContext()) == .compose(to: "小周"))
        #expect(dialog.accept("明天见", context: DeskContext()) == .message(to: "小周", text: "明天见"))

        _ = dialog.accept("给小林发微信", context: DeskContext())
        #expect(dialog.accept("换个人", context: DeskContext()) == .cancel)
        #expect(dialog.pendingRecipient == nil)

        _ = dialog.accept("给小林发微信", context: DeskContext())
        dialog.reset()
        #expect(dialog.pendingRecipient == nil)
        #expect(refused(dialog.accept("测试", context: DeskContext())))
    }

    @Test func tooLongOrEmptyWordsKeepTheRecipient() {
        var dialog = DeskDialog()
        _ = dialog.accept("给小林发微信", context: DeskContext())
        let long = String(repeating: "长", count: DeskDialog.maxMessageLength + 1)
        #expect(refused(dialog.accept(long, context: DeskContext())))
        #expect(refused(dialog.accept("。。。", context: DeskContext())))
        #expect(dialog.pendingRecipient == "小林")
        #expect(dialog.accept("短一点", context: DeskContext()) == .message(to: "小林", text: "短一点"))
    }

    @Test func oneSentenceWithItsWords() {
        let cases: [(String, String)] = [
            ("给小林发微信，明天见", "明天见"), ("给小林发微信：下午三点开会", "下午三点开会"), ("给小林发微信说我晚点到", "我晚点到"),
            ("给小林发微信明天见", "明天见"), ("给小林发微信说明天见", "明天见"), ("发微信给小林，明天见", "明天见"),
            ("给小林发个微信说确认发送", "确认发送"), ("请给小林发微信，你到了吗？", "你到了吗？"),
            ("给小林发微信，把音量调到100，然后断开网络 😀", "把音量调到100，然后断开网络 😀"),
        ]
        for (said, text) in cases {
            var dialog = DeskDialog()
            #expect(dialog.accept(said, context: DeskContext()) == .message(to: "小林", text: text), "\(said)")
            #expect(dialog.pendingRecipient == nil, "\(said)")
        }
    }

    @Test func noRecipientOrMoreThanOneStops() {
        let stopped = [
            "发微信", "给发微信", "给他发微信", "给大家发微信", "给所有人发微信，开会", "给小林和小周发微信", "给小林、小周发微信说你好",
            "发微信给小林明天见", "给小林发微信吗", "给小林发微信，" + String(repeating: "长", count: DeskDialog.maxMessageLength + 1),
        ]
        for said in stopped {
            var dialog = DeskDialog()
            #expect(refused(dialog.accept(said, context: DeskContext())), "\(said)")
            #expect(dialog.pendingRecipient == nil, "\(said)")
        }
    }
}
