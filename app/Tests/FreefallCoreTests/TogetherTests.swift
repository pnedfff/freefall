import Testing
@testable import FreefallCore

/// 「一起做」, the words: everything here is plain text in, values out.
@Suite struct TogetherLanguageTests {
    func said(_ text: String, voice: Bool = true) -> [TogetherPhrase] {
        TogetherParser.parse(text, voice: voice).map { $0.phrase }
    }

    @Test func speechWithoutPunctuationSplitsAtItsVerbs() {
        let chain: [TogetherPhrase] = [.step(.switchApp("备忘录")), .step(.find("项目")), .step(.switchApp("日历")), .step(.find("今天"))]
        #expect(said("切到备忘录查找项目再切到日历查找今天") == chain)
        #expect(said("切到 备忘录，查找 项目，再切到日历，查找 今天", voice: false) == chain)
        #expect(said("请帮我切到备忘录") == [.step(.switchApp("备忘录"))])
        #expect(said("向下滚动") == [.step(.scroll(up: false))])
        #expect(said("往上翻一点") == [.step(.scroll(up: true))])
        // A verb with nothing after it yet is not a step.
        #expect(said("切到备忘录查找") == [.step(.switchApp("备忘录"))])
    }

    @Test func pointingWordsMeanTheThingFoundLast() {
        #expect(said("点它") == [.step(.clickIt)])
        #expect(said("点击它") == [.step(.clickIt)])
        #expect(said("查找搜索点它") == [.step(.find("搜索")), .step(.clickIt)])
    }

    @Test func whatFollowsInputIsLiteral() {
        #expect(said("输入你好然后点击下一页") == [.step(.type("你好")), .step(.click("下一页"))])
        #expect(said("输入 你好，然后向下滚动", voice: false) == [.step(.type("你好")), .step(.scroll(up: false))])
        #expect(said("输入 你好，等一下", voice: false) == [.step(.type("你好，等一下"))])
        #expect(said("输入「你好，然后点击下一页」", voice: false) == [.step(.type("你好，然后点击下一页"))])
        #expect(said("输入明天再见") == [.step(.type("明天再见"))])
    }

    @Test func wordsThatStopAreHeardAnywhereInSpeech() {
        #expect(said("等一下") == [.pause])
        #expect(said("点击搜索等一下") == [.step(.click("搜索")), .pause])
        #expect(said("输入你好等一下") == [.step(.type("你好")), .pause])
        #expect(said("别点") == [.pause])
        #expect(said("取消") == [.cancel])
        #expect(said("停止") == [.stop])
        #expect(said("继续") == [.resume])
        #expect(said("结束") == [.end])
        #expect(said("确认") == [.approve])
        // As a target they are a target, and typed text keeps its words.
        #expect(said("点击暂停") == [.step(.click("暂停"))])
        #expect(said("点击 取消", voice: false) == [.step(.click("取消"))])
        // Only as a whole clause.
        #expect(said("退出登录") == [.unknown("退出登录")])
        #expect(said("停车场") == [.unknown("停车场")])
    }

    @Test func aChangeOfMindNamesWhatToReplace() {
        #expect(said("不是今天改成明天") == [.correct(from: "今天", to: "明天")])
        #expect(said("不是今天，改成明天", voice: false) == [.correct(from: "今天", to: "明天")])
        #expect(said("不是这个换成明天") == [.correct(from: nil, to: "明天")])
        #expect(said("改成明天") == [.correct(from: nil, to: "明天")])
        #expect(said("不对是明天") == [.correct(from: nil, to: "明天")])
        #expect(said("那后天呢", voice: false) == [.correct(from: nil, to: "后天")])
        // Without a replacement it is only an objection.
        #expect(said("不对") == [.objection])
        #expect(said("不是今天") == [.objection])
    }

    @Test func selectedTextIsCarriedNotCopied() {
        #expect(said("把选中的文字输入到备忘录") == [.step(.grab), .step(.switchApp("备忘录")), .step(.typeCarried)])
        #expect(said("把选中的文字填到这里") == [.step(.grab), .step(.typeCarried)])
    }

    @Test func clausesKnowWhereTheyBegin() {
        let clauses = TogetherParser.parse("查找项目等一下切到日历", voice: true)
        #expect(clauses.map { $0.phrase } == [.step(.find("项目")), .pause, .step(.switchApp("日历"))])
        #expect(clauses.map { $0.start } == [0, 4, 7])
    }

    // MARK: - Apps

    let notes = TogetherApp(pid: 11, name: "备忘录", bundleID: "com.apple.Notes")
    let calendar = TogetherApp(pid: 12, name: "日历", bundleID: "com.apple.iCal")
    let safari = TogetherApp(pid: 13, name: "Safari浏览器", bundleID: "com.apple.Safari")
    let chrome = TogetherApp(pid: 14, name: "Google Chrome", bundleID: "com.google.Chrome")
    let wechat = TogetherApp(pid: 15, name: "微信", bundleID: "com.tencent.xinWeChat")
    let vault = TogetherApp(pid: 16, name: "1Password", bundleID: "com.1password.1password")

    @Test func browserPageIsNotAnApplicationOrSearch() {
        let tab = TogetherPhrase.step(.browserTab("蓝鲸计划"))
        let browser = TogetherPhrase.step(.switchApp("浏览器"))
        for voice in [true, false] {
            #expect(said("打开我浏览器的蓝鲸计划网页", voice: voice) == [browser, tab])
            #expect(said("打开我的浏览器里的蓝鲸计划网页", voice: voice) == [browser, tab])
            #expect(said("切到蓝鲸计划标签页", voice: voice) == [browser, tab])
            #expect(said("打开 Chrome 里的蓝鲸计划网页", voice: voice) == [.step(.switchApp("Chrome")), tab])
            #expect(said("打开备忘录", voice: voice) == [.step(.switchApp("备忘录"))])
            #expect(said("打开浏览器", voice: voice) == [browser])
        }
        #expect(said("输入 打开我浏览器的蓝鲸计划网页", voice: false) == [.step(.type("打开我浏览器的蓝鲸计划网页"))])
    }

    @Test func neverUseAnUnrelatedAppAsBrowser() {
        let firefox = TogetherApp(pid: 17, name: "Firefox", bundleID: "org.mozilla.firefox")
        let other = TogetherApp(pid: 18, name: "浏览器", bundleID: "test.editor")
        let running = [other, safari, chrome]
        #expect(TogetherApps.browser(running: running, front: safari) == .one(safari))
        #expect(TogetherApps.browser(running: running, front: notes) == .one(chrome))
        #expect(TogetherApps.browser(running: [other], front: other) == .none)
        #expect(TogetherApps.browser(running: [safari, firefox], front: other) == .ambiguous([safari, firefox]))
    }

    @Test func aSpokenNameMeansOneRunningAppOrNone() {
        let running = [notes, calendar, safari, chrome, wechat, vault]
        #expect(TogetherApps.resolve("备忘录", running: running) == .one(notes))
        #expect(TogetherApps.resolve("Notes", running: running) == .one(notes))
        #expect(TogetherApps.resolve("备忘录应用", running: running) == .one(notes))
        #expect(TogetherApps.resolve("日历里", running: running) == .one(calendar))
        #expect(TogetherApps.resolve("谷歌浏览器", running: running) == .one(chrome))
        #expect(TogetherApps.resolve("微信聊天", running: running) == .one(wechat))
        // Two apps fit: it is never a guess.
        #expect(TogetherApps.resolve("浏览器", running: running) == .ambiguous([safari, chrome]))
        // Not running, or only part of a Latin name: nothing.
        #expect(TogetherApps.resolve("钉钉", running: running) == .none)
        #expect(TogetherApps.resolve("word", running: running) == .none)
        #expect(TogetherApps.resolve("", running: running) == .none)
        let twice = [TogetherApp(pid: 21, name: "终端", bundleID: "com.apple.Terminal"), TogetherApp(pid: 22, name: "终端", bundleID: "com.apple.Terminal")]
        #expect(TogetherApps.resolve("终端", running: twice) == .ambiguous(twice))
    }

    @Test func sendingDeletingAndPayingStayManual() {
        for label in ["发送", "删除", "确认付款", "立即支付", "Send", "Delete", "Sign out", "允许"] { #expect(TogetherSafety.sensitive(label), "\(label)") }
        for label in ["搜索", "下一页", "项目", "设置", "Search", "Sender name"] { #expect(!TogetherSafety.sensitive(label), "\(label)") }
        #expect(TogetherSafety.refusal.contains("手动"))
    }

    // MARK: - Transcript

    @Test func onlyWhatFollowsTheConsumedPartIsNew() {
        func pending(_ consumed: String, _ text: String) -> String { TogetherTranscript.pending(consumed: consumed, text: text).pending }
        func fresh(_ consumed: String, _ text: String) -> Bool { TogetherTranscript.pending(consumed: consumed, text: text).fresh }
        #expect(pending("", "查找项目") == "查找项目")
        #expect(pending("查找项目", "查找项目") == "")
        #expect(pending("查找项目", "查找项目点它") == "点它")
        // The recogniser rewrote what was already acted on: it is not done again.
        #expect(pending("查找项目", "查找 项目点它") == "点它")
        #expect(pending("查找项目", "查找项木") == "")
        #expect(pending("嗯嗯切到备忘录查找项目", "切到备忘录查找项目再查找计划") == "再查找计划")
        #expect(!fresh("查找项目", "查找 项目点它"))
        // Something else entirely is a new transcript.
        #expect(fresh("切到备忘录查找项目", "再切到日历"))
        #expect(pending("切到备忘录查找项目", "再切到日历") == "再切到日历")
    }
}

/// Feeds a session and answers its jobs from a script, the way the Mac would. Timers are sent by the test.
struct TogetherBench {
    static let notes = TogetherApp(pid: 11, name: "备忘录", bundleID: "com.apple.Notes")
    static let calendar = TogetherApp(pid: 12, name: "日历", bundleID: "com.apple.iCal")
    static let safari = TogetherApp(pid: 13, name: "Safari", bundleID: "com.apple.Safari")
    static let running = ["备忘录": notes, "日历": calendar]

    var s = TogetherSession()
    var ran: [TogetherJob] = []
    var all: [TogetherSession.Effect] = []
    /// What the Mac answers; nil leaves the job under way.
    var answer: (TogetherJob) -> TogetherOutcome? = TogetherBench.agree

    static func agree(_ job: TogetherJob) -> TogetherOutcome? {
        switch (job.stage, job.step) {
        case (.probe, .switchApp(let name)):
            guard let app = running[name] else { return .failed("没有找到正在运行的「\(name)」。") }
            return .app(app)
        case (.commit, .switchApp):
            guard let app = job.app else { return .failed("没有应用。") }
            return .app(app)
        case (.probe, .find(let text)), (.probe, .click(let text)):
            return .found("按钮「\(text)」")
        case (.probe, .type):
            return .found("文本框")
        case (.probe, .grab):
            return .selection("选中的字")
        case (.commit, .click), (.commit, .type), (.commit, .scroll):
            return .done("好了。")
        default:
            return .failed("不该有这一步。")
        }
    }

    @discardableResult
    mutating func send(_ event: TogetherSession.Event) -> [TogetherSession.Effect] {
        var out: [TogetherSession.Effect] = []
        var queue = [event]
        while !queue.isEmpty {
            let effects = s.handle(queue.removeFirst())
            out += effects
            for case .run(let job) in effects {
                ran.append(job)
                if let outcome = answer(job) { queue.append(.result(job, outcome)) }
            }
        }
        all += out
        return out
    }

    var commits: [TogetherJob] { ran.filter { $0.stage == .commit } }
    var brief: [String] { ran.map { "\($0.stage.rawValue) \($0.step.words)" } }
    var states: [TogetherSession.Item.State] { s.items.map { $0.state } }
    var asked: Bool { all.contains { if case .askConfirm = $0 { return true }; return false } }

    /// A session in operate mode with 备忘录 in front.
    static func operating() -> TogetherBench {
        var b = TogetherBench()
        b.send(.front(notes))
        b.send(.setMode(.operate))
        return b
    }
}

/// 「一起做」, the session: synthetic speech, timers and results. Nothing here touches a microphone, a screen or an app.
@Suite struct TogetherSessionTests {
    typealias Bench = TogetherBench
    let notes = TogetherBench.notes
    let calendar = TogetherBench.calendar
    let safari = TogetherBench.safari

    @Test func aSessionStartsInPreviewWithTheMicrophoneClosed() {
        let s = TogetherSession()
        #expect(s.mode == .preview && s.mic == .off && s.phase == .idle)
        #expect(s.items.isEmpty && s.confirm == nil && !s.listening)
        #expect(s.status == Together.welcome)
    }

    // MARK: - Speech that is still being said

    @Test func partialSpeechStartsWhatCanBeTakenBackBeforeItIsFinal() {
        var b = Bench()
        b.send(.front(safari))
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "切到备忘录", isFinal: false))
        #expect(b.ran.isEmpty)  // the name may still be growing
        // The next verb closes the clause: the app is found while the sentence goes on.
        b.send(.heard(token: token, text: "切到备忘录查找项", isFinal: false))
        #expect(b.brief == ["probe 切到「备忘录」"])
        #expect(b.s.context == notes && b.states.first == .done)
        // A clause that has stood for a moment may look, too.
        b.send(.timer(.settled(b.s.version)))
        #expect(b.brief == ["probe 切到「备忘录」", "probe 查找「项」"])
        // The recogniser finishes the word: the step is replaced, not added.
        b.send(.heard(token: token, text: "切到备忘录查找项目", isFinal: false))
        #expect(b.s.items.map { $0.step } == [.switchApp("备忘录"), .find("项目")])
        #expect(b.ran.count == 2)
        let whole = b.send(.heard(token: token, text: "切到备忘录查找项目", isFinal: true))
        #expect(b.brief == ["probe 切到「备忘录」", "probe 查找「项」", "probe 查找「项目」"])
        #expect(b.ran[2].app == notes)
        #expect(b.states == [.done, .done] && b.commits.isEmpty)
        #expect(b.s.goal == "切到备忘录查找项目")
        // Listening goes on without another press, under a new token.
        #expect(whole.contains(.openMic(token: token + 1)) && b.s.listening)
        // The recognition that ended has nothing more to say.
        b.send(.heard(token: token, text: "切到备忘录查找项目点它", isFinal: false))
        #expect(b.ran.count == 3 && b.s.items.count == 2)
    }

    @Test func aPauseInSpeechAndTheFinalTextDoNotRepeatSteps() {
        var b = Bench()
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "查找项目", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief == ["probe 查找「项目」"])
        // The transcript keeps the first sentence; only the new part is a request.
        b.send(.heard(token: token, text: "查找项目点它", isFinal: false))
        #expect(b.s.hearing == "点它")
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief == ["probe 查找「项目」", "probe 点击「项目」"])
        #expect(b.states == [.done, .done])
        // The final result repeats it all once more.
        b.send(.heard(token: token, text: "查找项目点它", isFinal: true))
        #expect(b.ran.count == 2 && b.s.items.count == 2 && b.commits.isEmpty)
        // A timer of a transcript that has moved on changes nothing.
        b.send(.timer(.quiet(1)))
        b.send(.timer(.settled(1)))
        #expect(b.ran.count == 2)
    }

    @Test func aRewrittenTranscriptDoesNotRepeatTheLastRequest() {
        var b = Bench()
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "切到备忘录查找项目", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.count == 2 && b.s.items.count == 2)
        // The recogniser starts its transcript over and says the same request again.
        b.send(.heard(token: token, text: "那个那个那个那切到备忘录查找项目", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.count == 2 && b.s.items.count == 2)
        // What comes after it is new.
        b.send(.heard(token: token, text: "那个那个那个那切到备忘录查找项目再查找计划", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief.last == "probe 查找「计划」" && b.ran.count == 3)
    }

    @Test func aBreathAfterTheVerbDoesNotLoseIt() {
        var b = Bench()
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "查找", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.isEmpty && b.s.hearing == "查找")
        b.send(.heard(token: token, text: "查找项目", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief == ["probe 查找「项目」"] && b.s.hearing.isEmpty)
        // "不对", a breath, then only the word that was meant.
        b.send(.heard(token: token, text: "查找项目不对", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.count == 1)
        b.send(.heard(token: token, text: "查找项目不对计划", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief == ["probe 查找「项目」", "probe 查找「计划」"])
        // Without an objection before it, a word alone is not a request.
        b.send(.heard(token: token, text: "查找项目不对计划天气", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.count == 2 && b.s.status.contains("没听懂"))
    }

    @Test func theSingleStepPathKeepsItsOwnRules() {
        // 本机识屏 still takes one step at a time; only 一起做 reads a chain.
        let chain = "查找 报表，然后点击下载"
        #expect(LocalVision.draftIssue(chain, provider: LocalVision.providerName) != nil)
        #expect(TogetherParser.parse(chain, voice: false).count == 2)
        for example in LocalVision.examples {
            #expect(LocalVision.draftIssue(example, provider: LocalVision.providerName) == nil)
            #expect(TogetherParser.parse(example, voice: false).count == 1, "\(example)")
        }
    }

    @Test func onlyOneJobIsUnderWayAtATime() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 甲，然后查找 乙，然后查找 丙"))
        #expect(b.ran.count == 1 && b.s.phase == .working)
        b.send(.result(b.ran[0], .found("文字「甲」")))
        #expect(b.ran.count == 2)
        b.send(.result(b.ran[1], .found("文字「乙」")))
        b.send(.result(b.ran[2], .found("文字「丙」")))
        #expect(b.states == [.done, .done, .done] && b.s.phase == .idle)
    }

    // MARK: - Preview and operate

    @Test func previewNeverAsksTheMacToChangeAnything() {
        var b = Bench()
        b.send(.front(safari))
        b.send(.typed("切到 备忘录，点击 搜索，输入 你好，然后向下滚动"))
        #expect(b.brief == ["probe 切到「备忘录」", "probe 点击「搜索」", "probe 输入“你好”"])
        #expect(b.commits.isEmpty && !b.asked)
        #expect(b.states == [.done, .done, .done, .done])
        for item in b.s.items { #expect(item.note.hasPrefix("预演"), "\(item.note)") }
        // Speech is no different.
        b.send(.mic(.granted))
        b.send(.heard(token: b.s.micToken, text: "点击搜索", isFinal: true))
        #expect(b.commits.isEmpty && !b.asked)
    }

    @Test func aClickIsAskedAboutEveryTimeAndUnfinishedSpeechNeverClicks() throws {
        var b = Bench.operating()
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "点击搜索", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        // Found, and that is all a partial transcript may do.
        #expect(b.brief == ["probe 点击「搜索」"])
        #expect(b.s.confirm == nil && !b.asked)
        b.send(.timer(.quiet(b.s.version)))
        let request = try #require(b.s.confirm)
        #expect(request.summary == "在「备忘录」点击「搜索」" && b.s.phase == .confirming)
        #expect(b.commits.isEmpty)
        b.send(.confirm(generation: request.generation, id: request.id, approved: true))
        #expect(b.brief == ["probe 点击「搜索」", "commit 点击「搜索」"])
        #expect(b.states == [.done])
        // The answer does not carry over to the next click.
        b.send(.typed("点击 设置"))
        #expect(b.s.phase == .confirming && b.commits.count == 1)
        let second = try #require(b.s.confirm)
        b.send(.confirm(generation: second.generation, id: second.id, approved: false))
        #expect(b.commits.count == 1 && b.states == [.done, .dropped])
    }

    @Test func onlyACompleteAnswerApprovesThePendingRequest() {
        var b = Bench.operating()
        b.send(.typed("输入 你好"))
        #expect(b.brief == ["probe 输入“你好”"])
        #expect(b.s.confirm?.summary == "在「备忘录」输入“你好”")
        b.send(.mic(.granted))
        b.send(.heard(token: b.s.micToken, text: "确认", isFinal: false))
        #expect(b.commits.isEmpty)
        b.send(.timer(.settled(b.s.version)))
        #expect(b.commits.isEmpty)
        b.send(.heard(token: b.s.micToken, text: "确认", isFinal: true))
        #expect(b.commits.map { $0.step } == [.type("你好")])
        #expect(b.commits[0].app == notes && b.states == [.done])
    }

    @Test func inOperateModeANamedAppIsSwitchedToWhileSpeaking() {
        var b = Bench.operating()
        b.send(.mic(.granted))
        b.send(.heard(token: b.s.micToken, text: "切到日历查找今", isFinal: false))
        #expect(b.brief == ["probe 切到「日历」", "commit 切到「日历」"])
        #expect(b.s.context == calendar)
        // In preview the same words only find the app.
        var p = Bench()
        p.send(.mic(.granted))
        p.send(.heard(token: p.s.micToken, text: "切到日历查找今", isFinal: false))
        #expect(p.brief == ["probe 切到「日历」"] && p.s.context == calendar)
    }

    @Test func sendingAndDeletingAreRefusedBeforeAnythingRuns() {
        var b = Bench.operating()
        b.send(.typed("点击 发送，然后查找 项目"))
        #expect(b.ran.isEmpty && !b.asked)
        #expect(b.states == [.failed, .dropped])
        #expect(b.s.status == TogetherSafety.refusal)
    }

    // MARK: - Across apps

    @Test func aChainAcrossAppsStopsWhereAStepIsNotConfirmed() {
        var b = Bench.operating()
        b.answer = { job in
            if job.stage == .commit, case .switchApp(let name) = job.step, name == "日历" { return .failed("没能切到「日历」，已停下。") }
            return Bench.agree(job)
        }
        b.send(.typed("切到 备忘录，查找 项目，再切到日历，查找 今天"))
        #expect(b.brief == ["probe 切到「备忘录」", "commit 切到「备忘录」", "probe 查找「项目」", "probe 切到「日历」", "commit 切到「日历」"])
        #expect(b.states == [.done, .done, .failed, .dropped])
        #expect(b.s.context == notes && b.s.status == "没能切到「日历」，已停下。")
        // An app that is not running fails the same way.
        b.send(.typed("切到 钉钉，查找 今天"))
        #expect(Array(b.states.suffix(2)) == [.failed, .dropped])
        #expect(b.ran.last?.step == .switchApp("钉钉") && b.ran.last?.stage == .probe)
    }

    @Test func aChangeOfMindReplacesTheTargetInTheSameApp() {
        var b = Bench()
        b.send(.front(safari))
        b.send(.typed("切到 备忘录，查找 项目，再切到日历，查找 今天"))
        #expect(b.brief == ["probe 切到「备忘录」", "probe 查找「项目」", "probe 切到「日历」", "probe 查找「今天」"])
        #expect(b.ran[1].app == notes && b.ran[3].app == calendar)
        b.send(.typed("不是今天，改成明天"))
        #expect(b.ran.last?.step == .find("明天") && b.ran.last?.app == calendar)
        // The app in front is still the one the user was in; the step keeps its own.
        b.send(.typed("那后天呢"))
        #expect(b.ran.last?.step == .find("后天") && b.ran.last?.app == calendar)
        #expect(b.commits.isEmpty && b.ran.count == 6)
        // "点它" is the thing found last.
        b.send(.typed("点它"))
        #expect(b.ran.last?.step == .click("后天") && b.ran.last?.app == calendar)
    }

    @Test func aChangeOfMindReplacesAStepThatIsWaitingForItsAnswer() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        let out = b.send(.typed("不是搜索，改成设置"))
        #expect(out.contains(.dismissConfirm))
        let second = try #require(b.s.confirm)
        #expect(second.summary == "在「备忘录」点击「设置」" && second.generation > first.generation)
        #expect(b.s.items.count == 1 && b.commits.isEmpty)
        // The answer to the question that was withdrawn does nothing.
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.commits.isEmpty && b.s.phase == .confirming)
    }

    @Test func anObjectionStopsThingsBeforeTheReplacementIsSaid() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "查找今天", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        #expect(b.ran.count == 1 && b.s.phase == .working)
        let out = b.send(.heard(token: token, text: "查找今天不是", isFinal: false))
        #expect(out.contains(.cancel(generation: b.s.generation)) && b.s.phase == .paused)
        b.send(.heard(token: token, text: "查找今天不是今天改成明天", isFinal: false))
        #expect(b.ran.count == 1)
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.ran.count == 2 && b.ran[1].step == .find("明天") && b.ran[1].generation > b.ran[0].generation)
        #expect(b.s.items.count == 1)
        // The look that was cut off reports late.
        b.send(.result(b.ran[0], .found("文字「今天」")))
        #expect(b.s.items[0].state == .probing && b.s.found == nil)
    }

    @Test func selectedTextIsCarriedToAnotherAppAndAskedAbout() throws {
        var b = Bench()
        b.send(.front(safari))
        b.send(.setMode(.operate))
        b.send(.typed("把选中的文字输入到备忘录"))
        #expect(b.brief == ["probe 读取选中的文字", "probe 切到「备忘录」", "commit 切到「备忘录」", "probe 输入“选中的字”"])
        #expect(b.ran[0].app == safari)
        let request = try #require(b.s.confirm)
        #expect(request.summary == "在「备忘录」输入“选中的字”")
        b.send(.confirm(generation: request.generation, id: request.id, approved: true))
        #expect(b.commits.last?.step == .type("选中的字") && b.commits.last?.app == notes)
        // With nothing found yet, "它" points at nothing.
        var empty = Bench()
        empty.send(.typed("点它"))
        #expect(empty.ran.isEmpty && empty.states == [.failed])
    }

    // MARK: - Stopping

    @Test func aWordCutsOffAConfirmationAndAnActUnderWay() throws {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        b.send(.mic(.granted))
        let token = b.s.micToken
        // Heard in a partial transcript: the question is withdrawn at once.
        let said = b.send(.heard(token: token, text: "等一下", isFinal: false))
        #expect(b.s.phase == .paused && b.s.confirm == nil)
        #expect(said.contains(.dismissConfirm) && said.contains(.cancel(generation: b.s.generation)))
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.commits.isEmpty)
        // "继续" finds the target again and asks again.
        b.send(.heard(token: token, text: "等一下继续", isFinal: false))
        #expect(b.s.phase == .paused)
        b.send(.timer(.quiet(b.s.version)))
        let second = try #require(b.s.confirm)
        #expect(second.generation > first.generation)
        #expect(b.ran.filter { $0.stage == .probe }.count == 2)
        b.send(.confirm(generation: second.generation, id: second.id, approved: true))
        #expect(b.s.phase == .working && b.commits.count == 1)
        // Cut off while the click is under way.
        b.send(.heard(token: token, text: "等一下继续别点", isFinal: false))
        #expect(b.s.phase == .paused && b.states == [.held])
        // It had already happened: that is recorded, and "继续" does not click again.
        b.send(.result(b.commits[0], .done("已点击。")))
        #expect(b.states == [.done])
        b.send(.typed("继续"))
        #expect(b.commits.count == 1 && b.s.phase == .idle)
    }

    @Test func lateResultsOfAnEarlierGenerationAreNotUsed() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.typed("查找 项目"))
        let old = b.ran[0]
        b.send(.pause)
        #expect(b.s.phase == .paused && b.s.generation > old.generation)
        b.send(.result(old, .found("按钮「项目」")))
        #expect(b.states == [.held] && b.s.found == nil)
        b.send(.resume)
        #expect(b.ran.count == 2 && b.ran[1].generation > old.generation)
        b.send(.result(old, .failed("旧的结果")))
        #expect(b.states == [.probing])
        b.send(.result(b.ran[1], .found("按钮「项目」")))
        #expect(b.states == [.done])
    }

    @Test func escapeTwiceRevokesEveryGenerationAndConfirmation() throws {
        var b = Bench.operating()
        b.send(.mic(.granted))
        b.send(.typed("点击 搜索"))
        let request = try #require(b.s.confirm)
        let out = b.send(.escapeTwice)
        #expect(out.contains(.dismissConfirm) && out.contains(.mode(.preview)) && out.contains(.closeMic))
        #expect(b.s.mode == .preview && b.s.mic == .off && b.s.phase == .idle && b.s.confirm == nil)
        #expect(b.states == [.dropped])
        b.send(.confirm(generation: request.generation, id: request.id, approved: true))
        b.send(.resume)
        #expect(b.commits.isEmpty && b.ran.count == 1)
    }

    @Test func realInputAndAnotherAppInFrontPauseOperateMode() {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("向下滚动"))
        #expect(b.s.phase == .working && b.commits.count == 1)
        b.send(.userInput)
        #expect(b.s.phase == .paused && b.states == [.held])
        // Waiting for an answer about 备忘录 while 日历 comes to the front.
        var c = Bench.operating()
        c.send(.typed("点击 搜索"))
        c.send(.front(calendar))
        #expect(c.s.phase == .paused && c.s.confirm == nil && c.s.status.contains("备忘录"))
        // The switch the session itself asked for is not a surprise.
        var d = Bench.operating()
        d.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        d.send(.typed("切到 日历"))
        d.send(.front(calendar))
        #expect(d.s.phase == .working)
        d.send(.result(d.commits[0], .app(calendar)))
        #expect(d.states == [.done] && d.s.context == calendar)
        // In preview nothing is acting, so nothing is taken over.
        var p = Bench()
        p.answer = { _ in nil }
        p.send(.typed("查找 项目"))
        p.send(.userInput)
        #expect(p.s.phase == .working)
    }

    @Test func theAppInFrontIsFollowedWhileNothingIsUnderWay() {
        var s = TogetherSession()
        _ = s.handle(.front(notes))
        #expect(s.context == notes)
        _ = s.handle(.front(calendar))
        #expect(s.context == calendar)
        _ = s.handle(.front(nil))  // Freefall itself
        #expect(s.context == calendar && s.front == nil)
    }

    @Test func changingModeDropsWhatWasAskedForUnderTheOldOne() {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let out = b.send(.setMode(.preview))
        #expect(out.contains(.dismissConfirm) && out.contains(.mode(.preview)))
        #expect(b.s.confirm == nil && b.states == [.dropped] && b.s.phase == .idle)
        #expect(b.commits.isEmpty)
    }

    // MARK: - Microphone and time

    @Test func onlyAPressOpensTheMicrophone() {
        var s = TogetherSession()
        let blocked = s.handle(.mic(.blocked(.micDenied)))
        #expect(blocked.isEmpty && s.mic == .off && s.status == Dictation.Notice.micDenied.text)
        let asked = s.handle(.mic(.undetermined))
        #expect(asked == [.requestAccess(token: 1)] && s.mic == .authorizing)
        // The answer never opens it, even a yes.
        let granted = s.handle(.authorized(token: 1, .granted))
        #expect(granted.isEmpty && s.mic == .off && s.status.contains("再点一次"))
        // An answer that comes after the press was taken back changes nothing.
        _ = s.handle(.mic(.undetermined))
        let late = s.micToken
        let takenBack = s.handle(.mic(.undetermined))
        #expect(takenBack.isEmpty && s.mic == .off)
        let lateYes = s.handle(.authorized(token: late, .granted))
        let lateNo = s.handle(.authorized(token: late, .blocked(.speechDenied)))
        #expect(lateYes.isEmpty && lateNo.isEmpty && s.mic == .off)
        // A press with access opens it; a failure closes it and says why.
        let opened = s.handle(.mic(.granted))
        #expect(opened.first == .openMic(token: s.micToken) && s.listening)
        let failed = s.handle(.micFailed(token: s.micToken, .micUnavailable))
        #expect(failed.contains(.closeMic) && s.mic == .off && s.status == Dictation.Notice.micUnavailable.text)
    }

    @Test func silenceClosesTheMicrophoneAndIdleOperateModeFallsBack() {
        var s = TogetherSession()
        _ = s.handle(.mic(.granted))
        let stale = s.handle(.timer(.micIdle(s.version - 1)))
        #expect(stale.isEmpty && s.listening)
        let idle = s.handle(.timer(.micIdle(s.version)))
        #expect(idle == [.closeMic] && s.mic == .off)
        // A recogniser that keeps giving up is restarted a few times, then left alone.
        _ = s.handle(.mic(.granted))
        for _ in 0..<Together.maxEmptyRuns {
            let out = s.handle(.speechEnded(token: s.micToken))
            #expect(out == [.timer(.restartMic(s.micToken), after: 0.4)])
        }
        let restarted = s.handle(.timer(.restartMic(s.micToken)))
        #expect(restarted == [.openMic(token: s.micToken)])
        let gaveUp = s.handle(.speechEnded(token: s.micToken))
        #expect(gaveUp.contains(.closeMic) && s.mic == .off)
        // Operate mode nobody uses goes back to preview.
        let on = s.handle(.setMode(.operate))
        #expect(on.contains(.mode(.operate)) && on.contains(.timer(.operateIdle(s.activity), after: Together.operateIdleSeconds)))
        let early = s.handle(.timer(.operateIdle(s.activity - 1)))
        #expect(early.isEmpty && s.mode == .operate)
        let back = s.handle(.timer(.operateIdle(s.activity)))
        #expect(back.contains(.mode(.preview)) && s.mode == .preview)
    }

    @Test func anUnansweredConfirmationMeansNo() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let request = try #require(b.s.confirm)
        #expect(b.all.contains(.timer(.confirm(generation: request.generation, id: request.id), after: Together.confirmSeconds)))
        let out = b.send(.timer(.confirm(generation: request.generation, id: request.id)))
        #expect(out.contains(.dismissConfirm) && b.s.confirm == nil)
        #expect(b.commits.isEmpty && b.states == [.dropped] && b.s.status == "没有确认，已取消。")
    }

    @Test func endingClosesEverythingAndNothingAfterItIsHeard() {
        var b = Bench.operating()
        b.send(.mic(.granted))
        b.send(.typed("点击 搜索"))
        let out = b.send(.end)
        #expect(out.contains(.closeMic) && out.contains(.dismissConfirm) && out.contains(.mode(.preview)) && out.last == .close)
        #expect(b.s.phase == .ended && b.s.mic == .off && b.s.mode == .preview)
        let typed = b.send(.typed("查找 项目"))
        let pressed = b.send(.mic(.granted))
        #expect(typed.isEmpty && pressed.isEmpty && b.ran.count == 1)
        // Said aloud it ends the session once the sentence is whole.
        var v = Bench()
        v.send(.mic(.granted))
        v.send(.heard(token: v.s.micToken, text: "结束", isFinal: false))
        #expect(v.s.phase == .idle)
        let spoken = v.send(.timer(.quiet(v.s.version)))
        #expect(spoken.contains(.close) && v.s.phase == .ended)
    }
}

/// 「一起做」, changing one's mind in plain words: text in, values out.
@Suite struct TogetherRevisionLanguageTests {
    func said(_ text: String, voice: Bool = true) -> [TogetherPhrase] {
        TogetherParser.parse(text, voice: voice).map { $0.phrase }
    }

    @Test func plainWordsForAChangeOfMindNameTheNewTarget() {
        for voice in [true, false] {
            #expect(said("不是今天，是明天", voice: voice) == [.correct(from: "今天", to: "明天")])
            #expect(said("不对，我说的是明天", voice: voice) == [.correct(from: nil, to: "明天")])
            #expect(said("找错了，换成明天", voice: voice) == [.correct(from: nil, to: "明天")])
            #expect(said("等一下，改成明天", voice: voice) == [.pause, .correct(from: nil, to: "明天")])
            #expect(said("选错了，不是今天，是明天", voice: voice) == [.correct(from: "今天", to: "明天")])
            #expect(said("不对，明天", voice: voice) == [.correct(from: nil, to: "明天")])
        }
        // Speech has no punctuation.
        #expect(said("不是今天是明天") == [.correct(from: "今天", to: "明天")])
        #expect(said("不是今天而是明天") == [.correct(from: "今天", to: "明天")])
        #expect(said("不是今天我说的是明天") == [.correct(from: "今天", to: "明天")])
        #expect(said("不对我说的是明天") == [.correct(from: nil, to: "明天")])
        #expect(said("找错了换成明天") == [.correct(from: nil, to: "明天")])
        #expect(said("等一下改成明天") == [.pause, .correct(from: nil, to: "明天")])
        // What is only said on the way to the target is not part of it.
        #expect(said("嗯不对啊是明天吧") == [.correct(from: nil, to: "明天")])
        #expect(TogetherParser.replacement("嗯，我说的是明天吧", voice: true) == "明天")
        #expect(TogetherParser.replacement("了解更多", voice: true) == "了解更多")
        // Quoted, the target is taken as it is.
        #expect(said("不对，是「是非题」", voice: false) == [.correct(from: nil, to: "是非题")])
    }

    @Test func anObjectionWithoutANewTargetIsOnlyAnObjection() {
        for voice in [true, false] {
            for text in ["选错了", "找错了", "点错了", "换一个", "换一个吧", "再换一个", "不是这个", "不是这个按钮", "我找错了", "不对"] {
                #expect(said(text, voice: voice) == [.objection], "\(text)")
            }
        }
        #expect(said("不对吧") == [.objection])
        // It keeps the name of what is wrong, when there is one.
        #expect(TogetherParser.parse("不是今天", voice: true).first?.disputed == "今天")
        for text in ["不是这个", "不是这个按钮", "选错了", "换一个"] {
            #expect(TogetherParser.parse(text, voice: true).first?.disputed == nil, "\(text)")
        }
        // "一个" is never a title, and "换一个" inside other words is not an objection.
        #expect(said("切换一个标签页", voice: false) == [.unknown("切换一个标签页")])
        #expect(said("点击 不对称加密", voice: false) == [.step(.click("不对称加密"))])
        // After "不对" a verb or a control word is still what it is.
        #expect(said("不对查找明天") == [.objection, .step(.find("明天"))])
        #expect(said("不对继续") == [.objection, .resume])
    }

    @Test func textAfterInputAndQuotedTargetsAreNotCorrections() {
        #expect(said("输入 不对，我说的是明天", voice: false) == [.step(.type("不对，我说的是明天"))])
        #expect(said("输入 找错了，换成明天", voice: false) == [.step(.type("找错了，换成明天"))])
        #expect(said("输入 等一下，改成明天", voice: false) == [.step(.type("等一下，改成明天"))])
        #expect(said("输入找错了换成明天") == [.step(.type("找错了换成明天"))])
        #expect(said("输入换一个") == [.step(.type("换一个"))])
        #expect(said("查找「不对，改成明天」", voice: false) == [.step(.find("不对，改成明天"))])
        #expect(said("查找「换一个」", voice: false) == [.step(.find("换一个"))])
    }

    @Test func aTabThatIsAlreadyOpenIsOneRequestForTheBrowser() {
        let tab: [TogetherPhrase] = [.step(.switchApp("浏览器")), .step(.browserTab("蓝鲸计划"))]
        for voice in [true, false] {
            #expect(said("帮我切到浏览器里已经打开的「蓝鲸计划」标签页", voice: voice) == tab)
            #expect(said("切到浏览器里已经打开的蓝鲸计划标签页", voice: voice) == tab)
            #expect(said("打开浏览器里已打开的蓝鲸计划网页", voice: voice) == tab)
            #expect(said("切到 Chrome 里打开着的「蓝鲸计划」标签页", voice: voice) == [.step(.switchApp("Chrome")), .step(.browserTab("蓝鲸计划"))])
        }
        // A verb inside the quoted title does not split it, and nothing becomes a search.
        #expect(said("切到浏览器里已经打开的「查找报告」标签页", voice: false) == [.step(.switchApp("浏览器")), .step(.browserTab("查找报告"))])
        // "打开" still asks for an app when it is not describing one.
        #expect(said("打开备忘录") == [.step(.switchApp("备忘录"))])
        #expect(said("切到日历打开备忘录") == [.step(.switchApp("日历")), .step(.switchApp("备忘录"))])
        #expect(said("切到已经打开的备忘录") == [.step(.switchApp("备忘录"))])
        let literal = "帮我切到浏览器里已经打开的「蓝鲸计划」标签页"
        #expect(said("输入 " + literal, voice: false) == [.step(.type(literal))])
    }
}

/// 「一起做」, changing one's mind while things are under way. Synthetic speech, timers and results only.
@Suite struct TogetherRevisionTests {
    typealias Bench = TogetherBench
    let notes = TogetherBench.notes
    let calendar = TogetherBench.calendar
    let safari = TogetherBench.safari

    // MARK: - Saying it

    @Test func typedCorrectionsInPlainWordsChangeTheSameTarget() {
        for line in ["等一下，改成明天", "不对，我说的是明天", "找错了，换成明天", "不是今天，是明天"] {
            var b = Bench()
            b.send(.front(safari))
            b.send(.typed("切到 日历，查找 今天"))
            #expect(b.brief == ["probe 切到「日历」", "probe 查找「今天」"])
            b.send(.typed(line))
            #expect(b.ran.count == 3 && b.ran.last?.step == .find("明天") && b.ran.last?.app == calendar, "\(line)")
            #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("今天"), .find("明天")], "\(line)")
            #expect(b.commits.isEmpty && b.s.phase == .idle, "\(line)")
        }
    }

    @Test func spokenCorrectionsStopAtOnceAndChangeTheTargetOnlyWhenWhole() {
        for line in ["等一下改成明天", "不对我说的是明天", "找错了换成明天", "不是今天是明天"] {
            var b = Bench.operating()
            b.send(.mic(.granted))
            b.send(.heard(token: b.s.micToken, text: "切到日历查找今天", isFinal: true))
            #expect(b.brief == ["probe 切到「日历」", "commit 切到「日历」", "probe 查找「今天」"])
            let token = b.s.micToken
            let before = b.s.generation
            // The first words end the generation. Nothing is changed yet.
            b.send(.heard(token: token, text: String(line.prefix(3)), isFinal: false))
            #expect(b.s.generation > before && b.ran.count == 3, "\(line)")
            b.send(.heard(token: token, text: line, isFinal: false))
            b.send(.timer(.settled(b.s.version)))
            #expect(b.ran.count == 3 && b.s.items.count == 2, "\(line)")
            // Whole, it is the same step with the new target, in the app it was said for.
            b.send(.heard(token: token, text: line, isFinal: true))
            #expect(b.ran.count == 4 && b.ran.last?.step == .find("明天") && b.ran.last?.stage == .probe, "\(line)")
            #expect(b.ran.last?.app == calendar && b.commits.count == 1, "\(line)")
            #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("今天"), .find("明天")], "\(line)")
            #expect(b.s.hint == .next("点它") && b.s.listening, "\(line)")
        }
    }

    @Test func anObjectionWithoutANewTargetAsksAndTheAnswerGoesOn() throws {
        for line in ["选错了", "找错了", "换一个", "不是这个"] {
            var b = Bench.operating()
            b.send(.typed("点击 搜索"))
            let first = try #require(b.s.confirm)
            let out = b.send(.typed(line))
            #expect(out.contains(.dismissConfirm) && b.s.confirm == nil && b.s.phase == .paused, "\(line)")
            #expect(b.s.status == TogetherSession.askWhat, "\(line)")
            #expect(b.s.items.map { $0.step } == [.click("搜索")] && b.ran.count == 1, "\(line)")
            // The question that was withdrawn cannot be answered any more.
            b.send(.confirm(generation: first.generation, id: first.id, approved: true))
            #expect(b.commits.isEmpty, "\(line)")
            // Only the answer names the new target, and the click is asked about again.
            b.send(.typed("设置"))
            let second = try #require(b.s.confirm)
            #expect(second.summary == "在「备忘录」点击「设置」" && second.generation > first.generation, "\(line)")
            #expect(b.s.items.map { $0.step } == [.click("设置")] && b.commits.isEmpty, "\(line)")
            b.send(.confirm(generation: second.generation, id: second.id, approved: true))
            #expect(b.commits.map { $0.step } == [.click("设置")], "\(line)")
        }
    }

    @Test func continueAfterAnObjectionKeepsTheRequestAsItWas() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        // Words that only look like an objection change nothing.
        b.send(.typed("切换一个标签页"))
        #expect(b.s.confirm == first && b.s.items.map { $0.step } == [.click("搜索")])
        b.send(.typed("选错了"))
        #expect(b.s.phase == .paused && b.s.confirm == nil)
        b.send(.resume)
        let again = try #require(b.s.confirm)
        #expect(again.summary == first.summary && again.generation > first.generation)
        #expect(b.ran.map { $0.step } == [.click("搜索"), .click("搜索")] && b.commits.isEmpty)
        // The question about a new target is over: a stray word is not one.
        b.send(.typed("明天"))
        #expect(b.s.items.map { $0.step } == [.click("搜索")] && b.s.confirm == again)
        #expect(b.s.status.contains("没听懂") && b.commits.isEmpty)
    }

    @Test func confirmAndHelpAfterAnObjectionAreNotANewTarget() throws {
        var b = Bench.operating()
        b.send(.typed("点击 搜索"))
        _ = try #require(b.s.confirm)
        b.send(.typed("不是这个"))
        b.send(.typed("确认"))
        #expect(b.commits.isEmpty && b.s.confirm == nil && b.s.phase == .paused)
        // "确认" was not the new target, and it ended the question.
        b.send(.typed("设置"))
        #expect(b.s.items.map { $0.step } == [.click("搜索")] && b.ran.count == 1)
        // A help question is answered. It is not a target either.
        b.send(.typed("换一个"))
        b.send(.typed("你能做什么"))
        #expect(b.s.status == TogetherGuide.answer && b.s.hint == .explore)
        b.send(.typed("设置"))
        #expect(b.s.items.map { $0.step } == [.click("搜索")] && b.ran.count == 1)
        #expect(b.commits.isEmpty && b.s.phase == .paused)
    }

    @Test func theAnswerReplacesTheStepTheObjectionNamed() {
        var b = Bench()
        b.send(.front(safari))
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "切到日历查找今天", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.brief == ["probe 切到「日历」", "probe 查找「今天」"])
        b.send(.heard(token: token, text: "切到日历查找今天不是日历", isFinal: false))
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.s.status == TogetherSession.askWhat && b.ran.count == 2)
        // A breath, then only the app that was meant: it replaces 日历, not the last thing said.
        b.send(.heard(token: token, text: "切到日历查找今天不是日历嗯备忘录吧", isFinal: false))
        #expect(b.ran.count == 2)
        b.send(.timer(.quiet(b.s.version)))
        #expect(Array(b.brief.suffix(2)) == ["probe 切到「备忘录」", "probe 查找「今天」"])
        #expect(b.ran.count == 4 && b.ran.last?.app == notes && b.s.context == notes && b.commits.isEmpty)
    }

    // MARK: - What a correction may touch

    @Test func aCorrectionThatNamesAStepThatIsNotThereChangesNothing() throws {
        var b = Bench.operating()
        b.send(.typed("查找 今天"))
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        let out = b.send(.typed("不是后天，改成明天"))
        // Nothing takes the place of the step that was named.
        #expect(b.s.items.map { $0.step } == [.find("今天"), .click("搜索")])
        #expect(out.contains(.dismissConfirm) && b.s.confirm == nil && b.s.phase == .paused)
        #expect(b.ran.count == 2 && b.commits.isEmpty && b.s.status.contains("后天"))
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.commits.isEmpty)
        // "继续" goes on with what was asked.
        b.send(.resume)
        #expect(b.s.confirm?.summary == first.summary && b.commits.isEmpty)
        // Named in one breath and answered in the next, it is still the step that was named.
        b.send(.typed("不是后天"))
        b.send(.typed("明天"))
        #expect(b.s.items.map { $0.step } == [.find("今天"), .click("搜索")] && b.s.status.contains("后天"))
        #expect(b.s.confirm == nil && b.commits.isEmpty)
    }

    @Test func whatWasCancelledIsNotBroughtBackByACorrection() throws {
        var b = Bench.operating()
        b.send(.typed("查找 今天"))
        b.send(.typed("点击 搜索，然后输入 你好"))
        let asked = try #require(b.s.confirm)
        b.send(.confirm(generation: asked.generation, id: asked.id, approved: false))
        #expect(b.states == [.done, .dropped, .dropped])
        let ran = b.ran.count
        // By name: the click that was declined is gone, and so is the text after it.
        b.send(.typed("不是搜索，改成设置"))
        #expect(b.states == [.done, .dropped, .dropped] && b.ran.count == ran && b.s.confirm == nil)
        // Without a name: the last thing said was cancelled, so an older step is not changed in its place.
        b.send(.typed("改成设置"))
        #expect(b.s.items.map { $0.step } == [.find("今天"), .click("搜索"), .type("你好")])
        #expect(b.states == [.done, .dropped, .dropped] && b.ran.count == ran && b.commits.isEmpty)
    }

    @Test func stepsThatWaitedForAFailedOneFollowItsCorrectionUnlessGivenUp() {
        var b = Bench()
        b.send(.front(safari))
        b.send(.typed("切到 钉钉，查找 今天"))
        #expect(b.states == [.failed, .dropped])
        b.send(.typed("不是钉钉，改成日历"))
        #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("今天")] && b.states == [.done, .done])
        #expect(b.ran.last?.step == .find("今天") && b.ran.last?.app == calendar)
        // After "取消" the same words bring back only the step they name.
        var c = Bench()
        c.send(.front(safari))
        c.send(.typed("切到 钉钉，查找 今天"))
        c.send(.typed("取消"))
        c.send(.typed("不是钉钉，改成日历"))
        #expect(c.s.items.map { $0.step } == [.switchApp("日历"), .find("今天")] && c.states == [.done, .dropped])
        #expect(c.ran.last?.step == .switchApp("日历"))
        // Said aloud, with the app failing while the sentence was still being said.
        var v = Bench()
        v.send(.front(safari))
        v.send(.mic(.granted))
        let token = v.s.micToken
        v.send(.heard(token: token, text: "切到钉钉查找今天", isFinal: false))
        v.send(.heard(token: token, text: "切到钉钉查找今天", isFinal: true))
        #expect(v.states == [.failed, .dropped])
        v.send(.heard(token: v.s.micToken, text: "不是钉钉改成日历", isFinal: true))
        #expect(v.states == [.done, .done] && v.ran.last?.step == .find("今天") && v.ran.last?.app == calendar)
    }

    @Test func repairingAFailedStepDoesNotBringBackTheActionsDroppedAfterIt() {
        let browser = safari
        var b = Bench.operating()
        b.answer = { job in
            switch (job.stage, job.step) {
            case (.probe, .switchApp("浏览器")):
                return .app(browser)
            case (.commit, .browserTab(let title)):
                // Two tabs carry the short title; a whole one is found.
                if title.hasSuffix("期") { return .done("已切到「\(title)」。") }
                return .failed("有 2 个标签符合。", recovery: .refineTitle)
            default:
                return TogetherBench.agree(job)
            }
        }
        b.send(.typed("打开浏览器的蓝鲸计划网页，然后向下滚动，再切到备忘录，输入 私有草稿"))
        #expect(b.states == [.done, .failed, .dropped, .dropped, .dropped] && b.ran.count == 3)
        // The title is put right: the tab, and nothing that was said after it.
        b.send(.typed("改成蓝鲸计划二期"))
        #expect(b.ran.count == 4 && b.ran.last?.step == .browserTab("蓝鲸计划二期") && b.ran.last?.app == browser)
        #expect(b.states == [.done, .done, .dropped, .dropped, .dropped])
        #expect(!b.asked && b.s.confirm == nil && b.s.context == browser && b.s.phase == .idle)
        b.send(.resume)
        #expect(b.ran.count == 4 && b.states == [.done, .done, .dropped, .dropped, .dropped])
        // Corrected once more, by name: again only the tab.
        b.send(.typed("不是二期，改成一期"))
        #expect(b.ran.count == 5 && b.ran.last?.step == .browserTab("蓝鲸计划一期") && b.ran.last?.app == browser)
        #expect(b.states == [.done, .done, .dropped, .dropped, .dropped, .done])
        // Naming the app goes there. The tab is not chosen again and the rest stays dropped.
        b.send(.typed("不是浏览器，改成日历"))
        #expect(Array(b.brief.suffix(2)) == ["probe 切到「日历」", "commit 切到「日历」"] && b.ran.count == 7)
        #expect(b.states == [.done, .done, .dropped, .dropped, .dropped, .done, .done])
        #expect(!b.ran.contains { $0.step == .scroll(up: false) || $0.step == .switchApp("备忘录") || $0.step == .type("私有草稿") })
        #expect(!b.asked && b.s.phase == .idle)
    }

    @Test func afterAFailedStepOnlyTheLooksSaidRightAfterItGoOn() {
        var b = Bench.operating()
        b.send(.typed("切到 钉钉，查找 今天，然后向下滚动，查找 明天"))
        #expect(b.states == [.failed, .dropped, .dropped, .dropped] && b.ran.count == 1)
        b.send(.typed("不是钉钉，改成日历"))
        // The app, and the look that waited for it. The scroll and what was said for the screen after it stay dropped.
        #expect(b.brief == ["probe 切到「钉钉」", "probe 切到「日历」", "commit 切到「日历」", "probe 查找「今天」"])
        #expect(b.states == [.done, .done, .dropped, .dropped] && b.ran.last?.app == calendar)
        // Corrected again without a name: it is the look that was done, not one that was dropped.
        b.send(.typed("改成后天"))
        #expect(b.ran.count == 5 && b.ran.last?.step == .find("后天") && b.ran.last?.app == calendar)
        #expect(b.s.items.map { $0.step } == [.switchApp("日历"), .find("今天"), .scroll(up: false), .find("明天"), .find("后天")])
        #expect(b.states == [.done, .done, .dropped, .dropped, .done])
        b.send(.resume)
        #expect(b.commits.map { $0.step } == [.switchApp("日历")] && b.ran.count == 5 && !b.asked)
    }

    @Test func aLateResultFromTheAppThatWasCorrectedAwayIsNotTheStepInTheNewApp() {
        var b = Bench.operating()
        b.answer = { job in
            if case .scroll = job.step { return nil }
            return TogetherBench.agree(job)
        }
        b.send(.typed("切到 日历，向下滚动"))
        let stale = b.commits[b.commits.count - 1]
        #expect(stale.step == .scroll(up: false) && stale.app == calendar && b.s.phase == .working)
        b.send(.typed("不是日历，是备忘录"))
        let current = b.commits[b.commits.count - 1]
        #expect(current.step == .scroll(up: false) && current.app == notes && current.generation > stale.generation)
        b.send(.pause)
        #expect(b.states == [.done, .done, .held])
        // The scroll in 日历 reports that it happened. That is not the scroll in 备忘录.
        b.send(.result(stale, .done("已向下滚动。")))
        #expect(b.states == [.done, .done, .held] && b.s.context == notes)
        // The one that was cut off in 备忘录 did happen: "继续" does not scroll again.
        b.send(.result(current, .done("已向下滚动。")))
        #expect(b.states == [.done, .done, .done])
        b.send(.resume)
        #expect(b.commits.filter { $0.step == .scroll(up: false) }.count == 2)
    }

    @Test func correctingTheAppLooksAgainThereButDoesNotRepeatWhatWasDone() {
        var b = Bench.operating()
        b.send(.typed("切到 日历，查找 今天，然后向下滚动"))
        #expect(b.brief == ["probe 切到「日历」", "commit 切到「日历」", "probe 查找「今天」", "commit 向下滚动"])
        b.send(.typed("不是日历，是备忘录"))
        // The app and the look are done again there. The scroll that already happened is not.
        #expect(Array(b.brief.suffix(3)) == ["probe 切到「备忘录」", "commit 切到「备忘录」", "probe 查找「今天」"])
        #expect(b.ran.count == 7 && b.ran.last?.app == notes && b.s.phase == .idle)
        #expect(b.commits.filter { $0.step == .scroll(up: false) }.count == 1)
    }

    @Test func aCorrectionWhileAClickWaitsNeverAsksAboutTheOldTargetAgain() throws {
        var b = Bench.operating()
        b.send(.typed("查找 今天，然后点它"))
        let first = try #require(b.s.confirm)
        #expect(first.summary == "在「备忘录」点击「今天」")
        b.send(.typed("不对，我说的是明天"))
        // The corrected look comes first, and "它" is then the new target.
        let second = try #require(b.s.confirm)
        #expect(second.summary == "在「备忘录」点击「明天」" && second.generation > first.generation)
        #expect(b.ran.map { $0.step } == [.find("今天"), .click("今天"), .find("明天"), .click("明天")])
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.commits.isEmpty && b.s.confirm == second)
    }

    @Test func aCorrectionDoesNotResumeAnotherRequestThatWasPaused() {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("查找 今天"))
        b.send(.typed("向下滚动"))
        #expect(b.commits.count == 1 && b.s.phase == .working)
        b.send(.userInput)
        #expect(b.states == [.done, .held])
        b.send(.typed("那后天呢"))
        // The look is corrected. The scroll the user took over still waits for "继续".
        #expect(b.ran.last?.step == .find("后天") && b.commits.count == 1)
        #expect(b.states == [.done, .held, .done] && b.s.phase == .paused)
        b.send(.resume)
        #expect(b.commits.count == 2 && b.commits[1].generation > b.commits[0].generation)
    }

    @Test func afterAStopOrAModeChangeEarlierStepsAreOutOfReach() {
        var b = Bench()
        b.send(.front(notes))
        b.send(.typed("点击 搜索"))
        #expect(b.states == [.done] && b.commits.isEmpty)
        // A step that was only previewed is not turned into a click by correcting it in operate mode.
        b.send(.setMode(.operate))
        b.send(.typed("改成设置"))
        #expect(b.s.items.count == 1 && b.s.confirm == nil && b.ran.count == 1)
        b.send(.typed("查找 今天"))
        b.send(.stop)
        b.send(.typed("那后天呢"))
        #expect(b.ran.last?.step == .find("今天") && b.s.items.count == 2 && b.s.status.contains("没有可以改"))
    }

    // MARK: - Lookups that are out of date

    @Test func aRewrittenPartialCancelsTheLookItReplaced() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "查找今天", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        #expect(b.ran.count == 1 && b.s.phase == .working)
        // The recogniser changes the word that is being looked for.
        let out = b.send(.heard(token: token, text: "查找明天", isFinal: false))
        #expect(out.contains(.cancel(generation: b.s.generation)) && b.s.generation > b.ran[0].generation)
        #expect(b.s.items.map { $0.step } == [.find("明天")] && b.ran.count == 1 && b.s.phase == .idle)
        b.send(.timer(.settled(b.s.version)))
        #expect(b.ran.count == 2 && b.ran[1].step == .find("明天") && b.ran[1].generation > b.ran[0].generation)
        // The look that was replaced reports late: nothing takes it for the new one.
        b.send(.result(b.ran[0], .found("按钮「今天」")))
        #expect(b.s.found == nil && b.states == [.probing])
        b.send(.result(b.ran[1], .found("按钮「明天」")))
        #expect(b.states == [.done] && b.s.found?.text == "明天")
    }

    @Test func wordsThatTurnIntoAnObjectionTakeTheirLookBack() {
        var b = Bench()
        b.answer = { _ in nil }
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.heard(token: token, text: "找错", isFinal: false))
        b.send(.timer(.settled(b.s.version)))
        #expect(b.ran.map { $0.step } == [.find("错")])
        let out = b.send(.heard(token: token, text: "找错了", isFinal: false))
        #expect(out.contains(.cancel(generation: b.s.generation)) && b.s.generation > b.ran[0].generation)
        #expect(b.s.items.isEmpty && b.s.phase == .idle)
        b.send(.result(b.ran[0], .found("文字「错」")))
        #expect(b.s.items.isEmpty && b.s.found == nil)
        b.send(.timer(.quiet(b.s.version)))
        #expect(b.s.status == TogetherSession.askWhat && b.ran.count == 1)
    }

    @Test func aLateResultOfTheStepAsItWasIsNotTakenForTheCorrectedOne() throws {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        #expect(b.commits.count == 1 && b.s.phase == .working)
        // Corrected while the click is under way, then paused before the new question is answered.
        b.send(.typed("不是搜索，改成设置"))
        #expect(b.s.confirm?.summary == "在「备忘录」点击「设置」")
        b.send(.pause)
        #expect(b.states == [.held])
        // The old click reports that it happened. That is not the click on 设置.
        b.send(.result(b.commits[0], .done("已点击。")))
        #expect(b.states == [.held] && b.s.items[0].step == .click("设置"))
        b.send(.resume)
        #expect(b.s.confirm?.summary == "在「备忘录」点击「设置」" && b.commits.count == 1)
    }

    @Test func keyboardTakeoverDropsASpeechTailWithoutSubmittingItsDraft() {
        var b = Bench.operating()
        b.send(.mic(.granted))
        let old = b.s.micToken
        b.send(.heard(token: old, text: "切到日历", isFinal: false))
        let version = b.s.version
        let effects = b.send(.editing("切到"))
        #expect(effects.contains(.closeMic) && !b.s.listening && b.s.heard.isEmpty)
        b.send(.heard(token: old, text: "切到日历然后向下滚动", isFinal: true))
        b.send(.timer(.quiet(version)))
        b.send(.timer(.settled(version)))
        #expect(b.ran.isEmpty && b.s.items.isEmpty && b.s.goal.isEmpty)
        b.send(.typed("查找 计划"))
        #expect(b.ran.map(\.step) == [.find("计划")] && b.s.context == notes)
    }

    @Test func editingWithdrawsTheQuestionButALiteralReplyStillWorks() throws {
        var b = Bench.operating()
        b.send(.mic(.granted))
        let token = b.s.micToken
        b.send(.typed("点击 搜索"))
        let stale = try #require(b.s.confirm)
        b.send(.editing("改"))
        b.send(.heard(token: token, text: "确认", isFinal: true))
        b.send(.confirm(generation: stale.generation, id: stale.id, approved: true))
        #expect(!b.s.listening && b.s.confirm == nil && b.states == [.held] && b.commits.isEmpty)
        b.send(.typed("改成设置"))
        let next = try #require(b.s.confirm)
        b.send(.editing("确"))
        b.send(.editing("确认。"))
        #expect(b.s.confirm == next && b.commits.isEmpty)
        b.send(.typed("确认。"))
        #expect(b.commits.map(\.step) == [.click("设置")])
    }

    @Test func aLateCommitCannotFinishANewerAttemptAtTheSameButton() throws {
        var b = Bench.operating()
        b.answer = { job in job.stage == .commit ? nil : Bench.agree(job) }
        b.send(.typed("点击 搜索"))
        let first = try #require(b.s.confirm)
        b.send(.confirm(generation: first.generation, id: first.id, approved: true))
        let stale = try #require(b.commits.first)
        // Return to exactly the same label and app, but with a new decision.
        b.send(.typed("改成设置"))
        b.send(.typed("改成搜索"))
        let again = try #require(b.s.confirm)
        b.send(.confirm(generation: again.generation, id: again.id, approved: true))
        let latest = try #require(b.commits.last)
        #expect(latest.id == stale.id && latest.step == stale.step && latest.app == stale.app)
        #expect(latest.generation > stale.generation)
        b.send(.pause)
        b.send(.result(stale, .done("最初的点击已完成")))
        #expect(b.states == [.held])
        b.send(.result(latest, .done("最新的点击已完成")))
        #expect(b.states == [.done])
        b.send(.resume)
        #expect(b.commits.count == 2 && b.s.confirm == nil)
    }

    @Test func aCorrectionAfterAPauseDoesNotRepeatWhatIsDone() {
        var b = Bench.operating()
        b.answer = { job in
            if case .find = job.step { return nil }
            return Bench.agree(job)
        }
        b.send(.typed("切到 日历，查找 今天"))
        #expect(b.brief == ["probe 切到「日历」", "commit 切到「日历」", "probe 查找「今天」"] && b.s.phase == .working)
        b.send(.pause)
        #expect(b.states == [.done, .held])
        b.send(.typed("等一下，改成明天"))
        // Only the look goes again, with the new word, in the app it was said for.
        #expect(b.ran.count == 4 && b.ran[3].step == .find("明天") && b.ran[3].app == calendar)
        #expect(b.commits.count == 1 && b.s.items.map { $0.step } == [.switchApp("日历"), .find("明天")])
        // Both looks report. Only the current one counts.
        b.send(.result(b.ran[2], .found("按钮「今天」")))
        #expect(b.states == [.done, .probing] && b.s.found == nil)
        b.send(.result(b.ran[3], .found("按钮「明天」")))
        #expect(b.states == [.done, .done] && b.s.found?.text == "明天")
    }

    // MARK: - Text and tabs

    @Test func whatFollowsInputStaysTextEvenWhenItReadsLikeACorrection() throws {
        var b = Bench.operating()
        b.send(.typed("查找 今天"))
        b.send(.typed("输入 不对，我说的是明天"))
        let request = try #require(b.s.confirm)
        #expect(request.summary == "在「备忘录」输入“不对，我说的是明天”")
        #expect(b.s.items.map { $0.step } == [.find("今天"), .type("不对，我说的是明天")])
        b.send(.confirm(generation: request.generation, id: request.id, approved: false))
        // Speech too, even while an objection waits for its answer.
        b.send(.typed("不对"))
        b.send(.mic(.granted))
        b.send(.heard(token: b.s.micToken, text: "输入找错了换成明天", isFinal: true))
        #expect(b.s.items.last?.step == .type("找错了换成明天") && b.s.confirm?.summary == "在「备忘录」输入“找错了换成明天”")
        #expect(b.s.items.filter { $0.step == .find("今天") }.count == 1 && b.commits.isEmpty)
    }

    @Test func anOpenTabIsFoundInTheBrowserAndNothingIsSearchedOrTyped() {
        let browser = safari
        let line = "帮我切到浏览器里已经打开的「蓝鲸计划」标签页"
        for spoken in [false, true] {
            var b = Bench()
            b.answer = { job in
                if job.stage == .probe, job.step == .switchApp("浏览器") { return .app(browser) }
                return TogetherBench.agree(job)
            }
            b.send(.front(notes))
            if spoken {
                b.send(.mic(.granted))
                b.send(.heard(token: b.s.micToken, text: line, isFinal: true))
            } else {
                b.send(.typed(line))
            }
            #expect(b.s.items.map { $0.step } == [.switchApp("浏览器"), .browserTab("蓝鲸计划")], "\(spoken)")
            // Preview: the browser is found and the tab is named. Nothing is looked for or typed.
            #expect(b.brief == ["probe 切到「浏览器」"] && b.states == [.done, .done] && b.s.context == browser, "\(spoken)")
        }
    }
}
