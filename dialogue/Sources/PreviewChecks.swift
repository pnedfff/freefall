import Foundation

/// Checks for the `--synthetic` run only. Every title, sentence and frame is
/// made up. Nothing here opens a microphone, plays a sound, asks for a
/// permission, reads a real session or sends anything anywhere.
@available(macOS 26.0,*)
@MainActor enum PreviewChecks {
    private static var t = 0.0
    private static func say(_ call:Conversation,_ text:String,final:Bool = true) {
        call.hear(SpokenSegment(text:text,start:t,end:t+0.9,final:final))
        t += 1.1
    }
    /// Two tools, one ID used in both, and one title that must be hidden.
    private static let shelf = [
        CallAddress(id:"s-1",title:"秋日市集 · 摊位报名"),
        CallAddress(id:"s-2",title:"海港日志 · 码头排班表"),
        CallAddress(id:"s-1",title:"海港排班 · 夜班交接",tool:.agy),
        CallAddress(id:"s-3",title:"灯塔维护 · 巡检记录",tool:.agy)]

    // MARK: Rules that need no call

    static func pure() {
        // Echo: the same words, digits against numerals, a homophone of the cue.
        var echo=EchoGuard()
        echo.began(TurnText.key("先显示分组预览，不移动文件。每分钟203字，再看 Finder。"),now:10)
        precondition(echo.resembles(TurnText.key("分组预览"),now:11,lenient:true))
        precondition(echo.resembles(TurnText.key("每分钟二百零三字"),now:11,lenient:true))
        precondition(echo.resembles(TurnText.key("每分钟203字"),now:11,lenient:false))
        precondition(!echo.resembles(TurnText.key("别替我点"),now:11,lenient:true))
        echo.note("请讲",until:20)
        precondition(echo.resembles(TurnText.key("请将"),now:12,lenient:false))
        echo.ended(now:12,tail:3)
        precondition(echo.resembles(TurnText.key("分组预览"),now:14,lenient:false))
        precondition(!echo.resembles(TurnText.key("分组预览"),now:16,lenient:false))
        echo.clear()
        precondition(!echo.resembles(TurnText.key("请讲"),now:12,lenient:true))
        // One differing provisional result waits; a second, a cut word or a final does not.
        var doubt=EchoGuard()
        precondition(!doubt.barges(final:false,cut:false,now:1))
        precondition(doubt.barges(final:false,cut:false,now:1.3))
        precondition(!doubt.barges(final:false,cut:false,now:9))
        precondition(doubt.barges(final:false,cut:true,now:9.1) && doubt.barges(final:true,cut:false,now:9.2))

        // Leaving the desk.
        precondition(LockPolicy.action(for:.screenLocked,connected:true,opening:false,allowed:true) == .guardedStandby)
        precondition(LockPolicy.action(for:.screenLocked,connected:true,opening:false,allowed:false) == .mute)
        precondition(LockPolicy.action(for:.screenLocked,connected:false,opening:true,allowed:true) == .mute)
        precondition(LockPolicy.action(for:.screenLocked,connected:false,opening:false,allowed:true) == .ignore)
        precondition(LockPolicy.action(for:.systemSleep,connected:true,opening:false,allowed:true) == .mute)
        precondition(LockPolicy.action(for:.sessionSwitched,connected:true,opening:false,allowed:true) == .mute)
        precondition(!LockPolicy.mayRestore(protectedDataAvailable:false,displayAwake:true))
        precondition(!LockPolicy.mayRestore(protectedDataAvailable:true,displayAwake:false))
        precondition(LockPolicy.mayRestore(protectedDataAvailable:true,displayAwake:true))

        // Voices: the old five in place, four more, one family at a time.
        precondition(VoiceTone.allCases.map(\.rawValue) == ["aiden","dylan","uncle_fu","serena","vivian","zm_013","zm_029","zf_001","zf_003"])
        precondition(VoiceTone.standard == .zf_001 && VoiceTone.zf_001.family == .kokoro && VoiceTone.serena.family == .qwen)
        precondition(VoiceFamily.kokoro.folder.hasSuffix("models/Kokoro-82M-zh-MLX"))
        precondition(VoiceFamily.qwen.folder.hasSuffix("models/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"))
        precondition(TonePhrase.parse("换成沉稳男声") == .pick(.zm_029))
        precondition(TonePhrase.parse("声音换成清亮女声。") == .pick(.zf_001))
        precondition(TonePhrase.parse("换成 Aiden") == .pick(.aiden))
        precondition(TonePhrase.parse("换成京腔") == .pick(.dylan))
        precondition(TonePhrase.parse("换个声音") == .browse(VoiceTone.allCases))
        precondition(TonePhrase.parse("换成女声") == .browse([.serena,.vivian,.zf_001,.zf_003]))
        for plain in ["第二个","换一个","切到第二个会话","换成第二个","声音大一点","不要换声音","用 Python 写","切到女声合唱那个会话"] {
            precondition(TonePhrase.parse(plain) == .none,plain)
        }
        precondition(TonePhrase.choice("第二个",from:[.serena,.vivian]) == .pick(.vivian))
        precondition(TonePhrase.choice("第五个",from:[.serena,.vivian]) == .missing)
        precondition(TonePhrase.choice("柔和女声",from:VoiceTone.allCases) == .pick(.zf_003))
        precondition(TonePhrase.choice("取消",from:VoiceTone.allCases) == .keep)
        precondition(TonePhrase.choice("今天先讨论接口",from:VoiceTone.allCases) == .none)
        precondition(TonePhrase.narration(VoiceTone.allCases).count <= 210)
        // The list is asked about in one short sentence and read by short
        // names; a number counts inside the list shown, and a number that
        // speaks of a session is not an answer to the voice list.
        precondition(TonePhrase.prompt.count <= 30 && !TonePhrase.prompt.contains("Aiden"))
        precondition(TonePhrase.narration([.serena,.vivian]).hasPrefix("一，温柔女声。二，明亮女声。"))
        precondition(TonePhrase.choice("女声",from:VoiceTone.allCases) == .browse([.serena,.vivian,.zf_001,.zf_003]))
        precondition(TonePhrase.choice("男声",from:[.serena,.vivian,.zf_001,.zf_003]) == .browse([.aiden,.dylan,.uncle_fu,.zm_013,.zm_029]))
        precondition(TonePhrase.choice("清亮",from:VoiceTone.allCases) == .browse([.aiden,.zf_001]))
        precondition(TonePhrase.choice("第三个",from:[.serena,.vivian,.zf_001,.zf_003]) == .pick(.zf_001))
        precondition(TonePhrase.choice("再念一遍",from:VoiceTone.allCases) == .again)
        for other in ["第二个会话","切到第二个会话","下一个会话","切换工具"] {
            precondition(TonePhrase.choice(other,from:VoiceTone.allCases) == .none,other)
        }
        // The engine field says what is loading or ready, and nothing after a close.
        let runner=SpokenReply()
        precondition(runner.family == nil && !runner.ready && runner.ticket == 0)
        runner.close()
        precondition(runner.family == nil && !runner.ready && runner.ticket == 0)

        // Tools and the catalogue.
        precondition(SessionTool.named("Claude Code") == .claude && SessionTool.named("Antigravity") == .agy)
        precondition(SessionTool.named("cursor") == nil)
        let old=try! JSONDecoder().decode([CallAddress].self,from:Data(#"[{"id":"s-1","title":"旧格式标题"}]"#.utf8))
        precondition(old.count == 1 && old[0].tool == .codex && old[0].key == "codex:s-1")
        let alias=try! JSONDecoder().decode([CallAddress].self,from:Data(#"[{"id":"s-1","title":"别名","tool":"Antigravity"}]"#.utf8))
        precondition(alias[0].tool == .agy)
        precondition((try? JSONDecoder().decode([CallAddress].self,from:Data(#"[{"id":"s-1","title":"未知工具","tool":"cursor"}]"#.utf8))) == nil)
        precondition(!CallAddress(id:"x-1",title:"正常\u{202E}反向").presentable && !CallAddress(id:"x-2",title:"  ？！ ").presentable)
        precondition(CallAddress(id:"x-3",title:"灯塔维护 · 巡检记录").presentable)
        precondition(CallRouter.closedTools(nil)?.isEmpty == true)
        precondition(CallRouter.closedTools(#"{"claude":"denied"}"#)?[.claude] == .denied)
        precondition(CallRouter.closedTools(#"{"cursor":"ready"}"#) == nil)
        precondition(RouteRequest.parse("切到 AGY 的海港排班",selecting:false) == RouteRequest(phrase:.topic("海港排班"),tool:.agy))
        precondition(RouteRequest.parse("Claude Code 刚才聊海港的那个",selecting:false) == RouteRequest(phrase:.topic("海港"),tool:.claude))
        precondition(RouteRequest.parse("Codex 的回复太慢了",selecting:false).phrase == .none)
        precondition(RouteRequest.parse("切换工具",selecting:false).phrase == .tools)
        precondition(RouteRequest.parse("A G Y",selecting:true,choosingTool:true) == RouteRequest(phrase:.list,tool:.agy))
        precondition(RouteRequest.parse("a级歪",selecting:true,choosingTool:true).tool == .agy)

        var router=CallRouter()
        precondition(router.bind(shelf,current:"s-1"))
        precondition(router.currentID == "s-1" && router.home == .codex && router.mixed)
        precondition(router.access[.agy] == .ready && router.access[.claude] == .offline)
        // The tool narrows first: the same ID in AGY is a different session.
        precondition(router.handle("切到 AGY 的海港排班") == .local)
        precondition(router.stage == .proposed && router.destination?.key == "agy:s-1" && router.scope == .agy)
        precondition(router.message.contains("AGY"))
        // Preview only: a confirmation never switches or sends.
        precondition(router.handle("确认") == .local && router.stage == .held && router.currentKey == "codex:s-1")
        _ = router.handle("取消")
        precondition(!router.holding && router.scope == nil)
        // A tool that is not connected is said so. No other tool is searched.
        precondition(router.handle("切到 Claude Code 的海港排班") == .local)
        precondition(router.stage == .idle && router.destination == nil)
        precondition(router.message.contains("Claude Code") && router.message.contains("没有改用"))
        // No tool named, and two tools have such a title: both are listed,
        // each with its tool, and neither is proposed. A tool name then
        // picks inside what the list found.
        _ = router.handle("切到海港那个会话")
        precondition(router.stage == .picking && router.destination == nil)
        precondition(Set(router.candidates.map(\.key)) == ["codex:s-2","agy:s-1"])
        precondition(router.narration.contains("Codex的") && router.narration.contains("AGY的"))
        _ = router.handle("AGY")
        precondition(router.destination?.key == "agy:s-1")
        _ = router.handle("取消")
        // Only one tool has it, and it is not the paired one: announced.
        _ = router.handle("切到灯塔那个会话")
        precondition(router.destination?.key == "agy:s-3" && router.message.contains("Codex里没有") && router.message.contains("AGY"))
        _ = router.handle("取消")
        // Choosing a tool by voice, narrowing, taking a step back, and the edges.
        _ = router.handle("切换工具")
        precondition(router.stage == .tools && router.narration.contains("AGY") && router.narration.contains("Claude Code，还没有连接"))
        _ = router.handle("第三个")
        precondition(router.stage == .tools && router.scope == nil && router.message.contains("没有改用"))
        _ = router.handle("A G Y")
        precondition(router.stage == .picking && router.candidates.map(\.key) == ["agy:s-1","agy:s-3"] && router.scope == .agy)
        precondition(router.narration.hasPrefix("AGY里") && router.narration.contains("二，灯塔维护"))
        _ = router.handle("灯塔")
        precondition(router.destination?.key == "agy:s-3")
        _ = router.handle("撤回")
        precondition(router.stage == .picking && router.candidates.count == 2 && router.scope == .agy)
        _ = router.handle("第二个")
        _ = router.handle("下一个")
        precondition(router.destination?.key == "agy:s-3" && router.message.contains("最后一条"))
        _ = router.handle("上一个")
        _ = router.handle("上一个")
        precondition(router.destination?.key == "agy:s-1" && router.message.contains("第一条"))
        _ = router.handle("摊位报名")
        precondition(router.stage == .picking && router.candidates.isEmpty && router.message.contains("没有去别的工具里找"))
        _ = router.handle("取消")
        // A tool without permission contributes nothing, whatever the list says.
        var gated=CallRouter()
        precondition(gated.bind(shelf,current:"s-1",closed:[.agy:.denied]))
        precondition(gated.directory.count == 2 && gated.access[.agy] == .denied && !gated.mixed)
        precondition(gated.handle("切到 AGY 的海港排班") == .local && gated.stage == .idle && gated.message.contains("没有授权"))
        // The paired session must be in the list, under its own tool.
        var stray=CallRouter()
        precondition(!stray.bind(shelf,current:"s-9") && !stray.bind(shelf,current:"s-3") && stray.directory.isEmpty)
        precondition(stray.bind(shelf,current:"s-3",tool:.agy) && stray.home == .agy)
        senses()
        phrases()
        coding()
    }

    /// This is a tool for talking about code; moving between sessions is
    /// one thing it does. To look for something is a request for a session
    /// only when the sentence ends by naming one, and a move with a bare
    /// name is a request only when that name is a title that is there.
    private static func coding() {
        var router=CallRouter()
        precondition(router.bind(trio,current:"home"))
        var bare=CallRouter()

        // "帮我找…那个会话": the polite lead goes first, the verb is still seen.
        precondition(RoutePhrase.parse("帮我找刚才聊界面的那个会话",selecting:false) == .topic("界面"))
        precondition(RoutePhrase.parse("帮我找海港排班的对话",selecting:false) == .topic("海港排班"))
        precondition(RoutePhrase.parse("请帮我找灯塔那条会话",selecting:false) == .topic("灯塔"))
        precondition(RoutePhrase.parse("你帮我找一下潮汐观测的会话",selecting:false) == .topic("潮汐观测"))
        precondition(RoutePhrase.parse("帮我找一下那个会话",selecting:false) == .list)
        precondition(RouteRequest.parse("帮我找 AGY 的海港排班那个会话",selecting:false) == RouteRequest(phrase:.topic("海港排班"),tool:.agy))
        for find in ["帮我找刚才聊界面的那个会话","帮我找海港排班的对话","请帮我找灯塔那条会话"] {
            // Answered here with a catalogue, and with none.
            precondition(router.handle(find) == .local,find)
            _ = router.handle("取消")
            precondition(bare.handle(find) == .local && !bare.holding && bare.message.contains("还没有可选的会话"),find)
        }
        precondition(router.handle("帮我找海港排班的对话") == .local && router.candidates.count == 3 && router.destination == nil)
        _ = router.handle("取消")
        precondition(router.handle("帮我找 AGY 的海港排班那个会话") == .local && router.destination?.key == "agy:h-1")
        _ = router.handle("取消")
        // Every other search is talk about code.
        for talk in ["帮我找这段代码的问题","帮我找出哪个测试会失败","帮我找一个更短的变量名","帮我找一下这个对话框的代码",
                     "帮我找找为什么会话超时","请帮我找一下内存泄漏的原因","帮我找出是谁改了那个对话","找一下最近的提交"] {
            precondition(RoutePhrase.parse(talk,selecting:false) == .none,talk)
            precondition(router.sense(talk) == .ordinary && router.handle(talk) == .pass && !router.holding,talk)
            precondition(bare.handle(talk) == .pass,talk)
        }

        // Dictation writes that "会话" as "绘画". Inside "找 … 聊/讨论 …
        // 那个/那条/的 绘画" it is still a session, with a catalogue and
        // with none; the topic is what was talked about.
        precondition(RoutePhrase.parse("帮我找刚才聊见面的那个绘画",selecting:false) == .topic("见面"))
        precondition(RoutePhrase.parse("帮我找刚才聊界面的那个绘画",selecting:false) == .topic("界面"))
        precondition(RoutePhrase.parse("请帮我找之前讨论过海港排班的那条绘画",selecting:false) == .topic("海港排班"))
        precondition(RoutePhrase.parse("帮我找聊海港排班的绘画",selecting:false) == .topic("海港排班"))
        precondition(RoutePhrase.parse("帮我找之前讨论过海港排班的那条会话",selecting:false) == .topic("海港排班"))
        for find in ["帮我找刚才聊见面的那个绘画","帮我找刚才聊界面的那个绘画"] {
            precondition(router.handle(find) == .local && router.holding && router.destination == nil,find)
            _ = router.handle("取消")
            precondition(bare.handle(find) == .local && !bare.holding && bare.message.contains("还没有可选的会话"),find)
        }
        precondition(router.handle("帮我找刚才聊海港排班的那个绘画") == .local && router.candidates.count == 3 && router.destination == nil)
        _ = router.handle("取消")
        // Without that structure a painting is a painting.
        for talk in ["帮我找一幅绘画","帮我找孩子的绘画","帮我找那个绘画软件","我在聊绘画","帮我找刚才聊的绘画",
                     "帮我找刚才聊的绘画教程","帮我找讨论区里的那个绘画","帮我找聊天记录里的绘画","帮我找出刚才聊界面的那个绘画"] {
            precondition(RoutePhrase.parse(talk,selecting:false) == .none,talk)
            precondition(router.sense(talk) == .ordinary && router.handle(talk) == .pass && !router.holding,talk)
            precondition(bare.handle(talk) == .pass,talk)
        }

        // A move with a bare name that is no title here: a branch, an
        // environment, a theme. Talk, with a catalogue and with none.
        for talk in ["切到 main 分支","切到主分支再看一下","切换到虚拟环境","切到 develop 分支跑一下测试","换到另一个终端",
                     "切换到深色主题","转到下一个函数","切到刚才那个报错的地方"] {
            precondition(router.sense(talk) == .ordinary && router.handle(talk) == .pass && !router.holding,talk)
            precondition(bare.sense(talk) == .ordinary && bare.handle(talk) == .pass,talk)
        }
        // What points at a session, names a tool, is a title that is there,
        // or steps through the list is still answered here.
        precondition(router.handle("切到海港那个会话") == .local && router.stage == .picking && router.candidates.count == 3)
        // Inside a selection a bare name is a keyword for it, never talk.
        precondition(router.handle("切到主分支") != .pass && router.holding)
        _ = router.handle("取消")
        precondition(router.handle("切到海港排班") == .local && router.candidates.count == 3 && router.destination == nil)
        _ = router.handle("取消")
        precondition(router.handle("切到刚才聊海港的那个") == .local && router.holding)
        _ = router.handle("取消")
        precondition(router.handle("切到 AGY 的海港排班") == .local && router.destination?.key == "agy:h-1")
        _ = router.handle("取消")
        precondition(router.handle("下一个") == .local && router.destination?.key == "codex:h-1")
        _ = router.handle("取消")
        precondition(router.handle("切到上一个") == .local && !router.holding && router.message.contains("第一条"))
        precondition(bare.handle("切到海港那个会话") == .local && bare.handle("切到 AGY 的海港排班") == .local && !bare.holding)
        precondition(bare.handle("下一个会话") == .local && bare.handle("切到ATV的海港排班") == .local)
    }

    /// A full catalogue: 24 made-up sessions, eight in each tool.
    private static let wide:[CallAddress] = SessionTool.allCases.flatMap { tool in
        (1...8).map { CallAddress(id:"w-\($0)",title:"潮汐观测 \(tool.rawValue) \($0)号记录",tool:tool) }
    }

    /// The exact short sentences that open the session list, the 24 places
    /// of a full catalogue, and the talk that is neither.
    private static func phrases() {
        // "换个会话", also as dictation writes it, with "我想" in front.
        for open in ["我想换个会话","我想换个绘画","换个绘画","换一个会话吧","换一个绘画","切换绘画吧","换个对话"] {
            precondition(RoutePhrase.parse(open,selecting:false) == .list,open)
        }
        var router=CallRouter()
        precondition(router.bind(shelf,current:"s-1"))
        // The whole sentence only: more words, a place, a refusal or a
        // number in passing are talk.
        for talk in ["我想换个绘画风格","换个绘画软件","青岛的春天适合去哪儿","今天我们聊聊 Claude Code","先不要切到下一个绘画",
                     "我想换个思路","第十一个测试挂了","我们有二十四个接口","第 11 行报错了"] {
            precondition(RoutePhrase.parse(talk,selecting:false) == .none,talk)
            precondition(router.sense(talk) == .ordinary && router.handle(talk) == .pass && !router.holding,talk)
        }
        precondition(router.handle("我想换个绘画") == .local && router.stage == .picking && router.candidates.count == 4)
        _ = router.handle("取消")

        // Places 11 to 24, said or written as digits, inside the list shown.
        precondition(wide.count == 24)
        var full=CallRouter()
        precondition(full.bind(wide,current:"w-1") && full.directory.count == 24)
        _ = full.handle("换个会话")
        precondition(full.stage == .picking && full.candidates.count == 24)
        for (said,place) in [("第十一条",11),("第11个",11),("十二号",12),("第二十个",20),("第24个",24),("第二十四条",24)] {
            precondition(full.handle(said) == .local && full.destination?.key == wide[place-1].key,said)
            _ = full.handle("撤回")
            precondition(full.stage == .picking && full.candidates.count == 24,said)
        }
        // Beyond the list: turned down as a place, and the list stays.
        for beyond in ["第二十五个","第25个","第0个","第九十九条"] {
            precondition(full.handle(beyond) == .local && full.destination == nil,beyond)
            precondition(full.stage == .picking && full.candidates.count == 24 && full.message.contains("没有这个序号"),beyond)
        }
        // A place is checked against the list that is shown, not the catalogue.
        _ = full.handle("AGY")
        precondition(full.scope == .agy && full.candidates.count == 8)
        precondition(full.handle("第八个") == .local && full.destination?.key == "agy:w-8")
        _ = full.handle("撤回")
        precondition(full.handle("第十一个") == .local && full.destination == nil && full.message.contains("没有这个序号"))
        _ = full.handle("取消")
        // Outside a selection, a number in a sentence stays talk.
        precondition(full.handle("第十一个测试挂了") == .pass && full.handle("十二号上线") == .pass && !full.holding)
    }

    /// What a first recogniser writes for a spoken move between sessions,
    /// and what must happen to it. Three tools hold a session with the same
    /// ID and the same title, next to the paired one. Every title is made up.
    private static let trio = [
        CallAddress(id:"home",title:"今日待办 · 晨会记录"),
        CallAddress(id:"h-1",title:"海港排班"),
        CallAddress(id:"h-1",title:"海港排班",tool:.agy),
        CallAddress(id:"h-1",title:"海港排班",tool:.claude)]

    private static func senses() {
        var router=CallRouter()
        precondition(router.bind(trio,current:"home"))
        let agy=RouteRequest(phrase:.topic("海港排班"),tool:.agy)
        // A clear request stays a clear request.
        precondition(router.sense("切到 AGY 的海港排班") == .command(agy))
        // The tool was not understood: a doubt, never a guess and never a
        // topic that would find the paired tool's session of the same name.
        precondition(router.sense("切到ATV的海港排班") == .unclear(.tool,topic:"海港排班"))
        precondition(router.sense("七到AJ外的海港排班") == .unclear(.tool,topic:"海港排班"))
        // The verb only sounds right, but the tool is plain.
        precondition(router.sense("七到AGY的海港排班") == .command(agy))
        // The verb only sounds right and nothing else is sure.
        precondition(router.sense("青岛海港排班那个绘画") == .unclear(.verb,topic:"海港排班那个绘画"))
        // "Claude Code" as it is usually written down.
        let claude=RouteRequest(phrase:.topic("海港排班"),tool:.claude)
        precondition(router.sense("切到 cloud cold 的海港排班") == .command(claude))
        precondition(router.sense("切到 Claude cold 的海港排班") == .command(claude))
        precondition(RouteRequest.parse("cloud cold 刚才聊海港的那个",selecting:false) == RouteRequest(phrase:.topic("海港"),tool:.claude))
        precondition(router.sense("klod kold 刚才聊海港的那个会话") == .unclear(.tool,topic:"海港"))
        precondition(router.sense("切到 AGY 的 Codex 那个会话") == .unclear(.clash,topic:""))
        // Talk stays talk: a refusal, tools being discussed, a place, a
        // painting, somebody's name, a count.
        for talk in ["先别切到下一个绘画","我在比较 Claude Code 和 Codex","Codex 的回复太慢了","青岛的海鲜很新鲜",
                     "青岛那边下雨了","我想学一点绘画","Robin 的方案更好","ATV 的续航怎么样","七到八个人就够了",
                     "祈祷这次能过","AGY 和 Claude Code 哪个快"] {
            precondition(router.sense(talk) == .ordinary || router.sense(talk) == .command(RouteRequest(phrase:.none,tool:nil)),talk)
            precondition(router.handle(talk) == .pass && !router.holding,talk)
        }

        // A doubt about the tool asks which tool, and proposes nothing.
        precondition(router.handle("切到ATV的海港排班") == .local)
        precondition(router.stage == .tools && router.destination == nil && router.wanted == "海港排班")
        precondition(router.message.contains("没听清是哪个工具"))
        // An answer that is again no tool keeps asking. It is not taken for the nearest name.
        precondition(router.handle("ATV") == .local && router.stage == .tools && router.destination == nil)
        // The tool, once named, is searched for the topic that was waiting.
        _ = router.handle("AGY")
        precondition(router.destination?.key == "agy:h-1" && router.scope == .agy)
        _ = router.handle("取消")
        // A doubt about the verb asks for the sentence again.
        precondition(router.handle("青岛海港排班那个绘画") == .local)
        precondition(!router.holding && router.destination == nil && router.message.contains("切到"))
        // Heard again as a clear request with no tool: three tools have the
        // title, so three are listed and none is proposed.
        precondition(router.handle("切到海港排班那个绘画") == .local)
        precondition(router.stage == .picking && router.candidates.count == 3 && router.destination == nil)
        precondition(router.narration.contains("Codex的海港排班") && router.narration.contains("Claude Code的海港排班"))
        _ = router.handle("Claude Code")
        precondition(router.destination?.key == "claude:h-1")
        _ = router.handle("取消")
        precondition(router.handle("七到AGY的海港排班") == .local && router.destination?.key == "agy:h-1")
        _ = router.handle("取消")
        precondition(router.handle("切到 AGY 的 Codex 那个会话") == .local)
        precondition(router.stage == .tools && router.message.contains("两个工具") && router.destination == nil)
        _ = router.handle("取消")

        // A tool that is refused or offline stops the request where it is.
        var shut=CallRouter()
        precondition(shut.bind(trio,current:"home",closed:[.claude:.denied]))
        precondition(shut.handle("切到 cloud cold 的海港排班") == .local)
        precondition(!shut.holding && shut.destination == nil && shut.message.contains("没有授权") && shut.message.contains("没有改用"))
        _ = shut.handle("切到ATV的海港排班")
        _ = shut.handle("第三个")
        precondition(shut.stage == .tools && shut.destination == nil && shut.message.contains("没有授权"))
        _ = shut.handle("取消")

        // No catalogue at all: the intent is still seen, and answered here.
        var bare=CallRouter()
        for move in ["切到 AGY 的海港排班","切到ATV的海港排班","七到AJ外的海港排班","切换工具","下一个会话"] {
            precondition(bare.handle(move) == .local && !bare.holding && bare.destination == nil,move)
            precondition(bare.message.contains("还没有可选的会话"),move)
        }
        precondition(bare.handle("今天先讨论接口") == .pass && bare.handle("先别切到下一个绘画") == .pass)

        // A confirmed preview is left only by an explicit way out.
        var kept=CallRouter()
        precondition(kept.bind(trio,current:"home"))
        _ = kept.handle("下一个")
        _ = kept.handle("确认")
        precondition(kept.stage == .held && kept.destination?.key == "codex:h-1" && kept.label.contains("仅预览"))
        precondition(!kept.message.contains("接通"))
        for word in ["上一个","第一个","确认","随便说一句别的"] {
            precondition(kept.handle(word) != .pass && kept.holding && kept.currentKey == "codex:home",word)
        }
        precondition(kept.handle("回到原会话") == .local && !kept.holding)
    }

    // MARK: A whole call, in the demo conversation

    /// Enters and leaves with the call listening. Returns the clock, so the
    /// caller's next segment is later than every segment used here.
    static func live(_ call:Conversation,clock:Double)->Double {
        t = clock+2
        precondition(call.stage == .listening && !call.routes.holding)
        blank()

        // A catalogue of two tools arrives through the same pipe message as before.
        call.mute()
        call.allowLockWake(true)
        precondition(!call.lockWake)
        let entries=shelf+[CallAddress(id:"s-9",title:"隐藏\u{202E}标题",tool:.agy)]
        let catalogue=String(decoding:try! JSONEncoder().encode(entries),as:UTF8.self)
        call.receive(["catalog":catalogue,"origin":"s-1","origin_tool":"codex","tools":#"{"claude":"denied"}"#])
        precondition(call.routes.directory.count == 4 && call.routes.access[.claude] == .denied)
        call.change(.listening)

        say(call,"切到 AGY 的海港排班。")
        precondition(call.routes.stage == .proposed && call.routes.destination?.key == "agy:s-1")
        precondition(call.showRoute && call.me.isEmpty)
        say(call,"确认。")
        precondition(call.routes.stage == .held && call.routes.currentKey == "codex:s-1")
        say(call,"这句话确认之后也不发回原会话。")
        precondition(call.routes.holding && call.me.isEmpty)
        say(call,"取消")
        precondition(!call.routes.holding)
        say(call,"切到 Claude Code 的海港排班。")
        precondition(!call.routes.holding && call.showRoute && call.me.isEmpty)
        precondition(call.routes.message.contains("没有授权") && call.routes.message.contains("没有改用"))
        say(call,"AGY 刚才聊灯塔的那个会话。")
        precondition(call.routes.destination?.key == "agy:s-3")
        say(call,"取消")
        say(call,"切换工具")
        precondition(call.routes.stage == .tools)
        say(call,"第二个")
        precondition(call.routes.stage == .picking && call.routes.scope == .agy && call.routes.candidates.count == 2)
        say(call,"撤回")
        precondition(call.routes.stage == .tools)
        say(call,"取消")
        precondition(!call.routes.holding)

        // Voices: an explicit request, the list it opens, and nothing else.
        var line=call.turn
        say(call,"换成沉稳男声。")
        precondition(call.tone == .zm_029 && call.localCheck && call.reply.contains("沉稳男声"))
        precondition(call.turn == line+1 && call.answered == call.turn && !call.showRoute)
        // "换个声音": one short question and the list on the screen, not
        // nine names read out.
        say(call,"换个声音")
        precondition(call.tonePicker?.count == 9 && call.reply == TonePhrase.prompt && !call.reply.contains("一，"))
        // "女声" narrows the list; now the short names are read, numbered as shown.
        say(call,"女声")
        precondition((call.tonePicker ?? []) == [.serena,.vivian,.zf_001,.zf_003] && call.tone == .zm_029)
        precondition(call.reply.hasPrefix("一，温柔女声。") && call.reply.contains("四，柔和女声"))
        say(call,"再念一遍")
        precondition(call.tonePicker?.count == 4 && call.reply.contains("三，清亮女声"))
        say(call,"第九个")
        precondition(call.tonePicker?.count == 4 && call.tone == .zm_029 && call.reply.contains("没有这个序号"))
        say(call,"第三个")
        precondition(call.tone == .zf_001 && call.tonePicker == nil)
        // A bare number outside the list is not a voice.
        say(call,"第二个")
        precondition(call.tone == .zf_001 && call.tonePicker == nil)
        // A number that names a session closes the voice list and goes to
        // the sessions; while a session is being chosen, a number is a
        // session and never a voice.
        say(call,"换成女声")
        precondition(call.tonePicker?.count == 4 && call.tone == .zf_001)
        say(call,"第二个会话")
        precondition(call.tonePicker == nil && call.tone == .zf_001)
        precondition(call.routes.stage == .proposed && call.routes.destination?.key == "codex:s-2")
        say(call,"取消")
        say(call,"切换工具")
        say(call,"第二个")
        precondition(call.routes.scope == .agy && call.tone == .zf_001 && call.tonePicker == nil)
        say(call,"取消")
        precondition(!call.routes.holding)
        say(call,"换成女声")
        precondition(call.tonePicker?.count == 4)
        say(call,"先说说接口怎么设计。")
        precondition(call.tonePicker == nil && call.tone == .zf_001 && call.me.contains("接口"))

        // Echo: the reply heard back never becomes a turn, a single odd
        // hypothesis does not stop the reply, the user still can, and a
        // change of voice does not let the old reply's tail through.
        call.rehearse("好，先比较两种写法，每分钟203字。")
        line=call.turn
        say(call,"先比较两种写法",final:false)
        say(call,"先比教两种写发",final:false)
        precondition(call.speaking && call.turn == line && call.partial.isEmpty)
        say(call,"我想插一句",final:false)
        precondition(call.speaking)
        say(call,"我想插一句话",final:false)
        precondition(!call.speaking && call.turn == line)
        say(call,"换成沉稳男声。")
        precondition(call.tone == .zm_029 && call.turn == line+1)
        say(call,"每分钟二百零三字")
        say(call,"每分钟203字")
        precondition(call.turn == line+1 && !call.me.contains("每分钟") && call.partial.isEmpty)

        // The locked desk. Default: the option is off and a lock closes the microphone.
        call.away(.screenLocked)
        precondition(call.stage == .muted && !call.guarded && !call.lockWake)
        call.desk(open:true)
        call.change(.listening)
        call.allowLockWake(true)
        precondition(call.lockWake)
        say(call,"我先记一个草稿想法。")
        call.receive(["line":String(call.turn),"reply":"好的，记下了这个草稿。"])
        precondition(!call.me.isEmpty && !call.reply.isEmpty)
        line=call.turn
        call.away(.screenLocked)
        precondition(call.stage == .standby && call.guarded)
        precondition(call.me.isEmpty && call.reply.isEmpty && call.partial.isEmpty && !call.showRoute)
        call.receive(["line":String(line),"reply":"这条迟到的回复锁屏后不能出现。"])
        precondition(call.reply.isEmpty)
        say(call,"小K小K")
        precondition(call.stage == .listening && call.guarded && call.turn == line)
        call.receive(["line":String(line),"reply":"这条迟到的回复锁屏后不能出现。"])
        precondition(call.reply.isEmpty)
        // Awake behind a locked screen: plain talk only.
        say(call,"切到海港那个会话。")
        precondition(!call.showRoute && !call.routes.holding && call.reply.contains("受限") && call.localCheck)
        say(call,"换成清亮女声。")
        precondition(call.tone == .zm_029 && call.reply.contains("受限"))
        say(call,"锁屏的时候也可以正常聊需求。")
        precondition(call.me.contains("正常聊需求"))
        call.receive(["line":String(call.turn),"reply":"可以，锁屏时只聊天。"])
        precondition(call.reply.contains("只聊天"))
        // A manual mute wins, nothing reopens the microphone, no catalogue is taken.
        call.mute()
        precondition(call.stage == .muted && call.guarded)
        call.away(.screenLocked)
        precondition(call.stage == .muted)
        call.receive(["catalog":#"[{"id":"z-1","title":"锁屏期间不该接收的目录"}]"#,"origin":"z-1"])
        precondition(call.routes.directory.count == 4)
        // Abilities return only with the desk reported open and a confirmation.
        call.confirmDesk(protectedDataAvailable:true)
        precondition(call.guarded)
        call.desk(open:true)
        call.confirmDesk(protectedDataAvailable:false)
        precondition(call.guarded)
        call.confirmDesk(protectedDataAvailable:true)
        precondition(!call.guarded && call.stage == .muted)
        // System sleep and a user switch close the microphone even with the option on.
        call.change(.listening)
        precondition(call.lockWake)
        call.away(.systemSleep)
        precondition(call.stage == .muted && !call.guarded)
        call.change(.listening)
        call.away(.sessionSwitched)
        precondition(call.stage == .muted && !call.guarded)
        call.change(.listening)
        call.standby()
        call.away(.screenLocked)
        precondition(call.stage == .standby && call.guarded)
        call.away(.systemSleep)
        precondition(call.stage == .muted && call.guarded)
        call.desk(open:true)
        call.confirmDesk(protectedDataAvailable:true)
        call.allowLockWake(false)
        precondition(!call.guarded && !call.lockWake)
        call.change(.listening)
        doubts(call)
        apart(call)
        rows(call)
        return t+2
    }

    /// A call of its own with no catalogue at all: what points at a session
    /// is answered on this Mac, and talk about code goes on as talk.
    private static func blank() {
        let call=Conversation(nil,synthetic:true)
        call.warm()
        precondition(call.stage == .ready && call.routes.directory.isEmpty)
        call.change(.listening)
        for find in ["帮我找刚才聊界面的那个会话","帮我找海港排班的对话","请帮我找灯塔那条会话","切到海港那个会话"] {
            say(call,find)
            precondition(call.forwarded == 0 && call.me.isEmpty && call.showRoute && !call.routes.holding,find)
            precondition(call.routes.message.contains("还没有可选的会话"),find)
        }
        var sent=0
        for talk in ["切到 main 分支","切到主分支再看一下","切换到虚拟环境","帮我找这段代码的问题","帮我找出哪个测试会失败","帮我找一个更短的变量名"] {
            say(call,talk)
            sent += 1
            precondition(call.forwarded == sent && !call.showRoute && !call.checking && !call.routes.holding,talk)
        }
        precondition(call.me.contains("变量名"))
        call.finish()
        precondition(call.stage == .done)
    }

    /// A full catalogue of 24 in the panel: every row can be clicked, and
    /// the same place can be said. Last here, because it replaces the catalogue.
    private static func rows(_ call:Conversation) {
        call.mute()
        let catalogue=String(decoding:try! JSONEncoder().encode(wide),as:UTF8.self)
        call.receive(["catalog":catalogue,"origin":"w-1","origin_tool":"codex"])
        precondition(call.routes.directory.count == 24)
        call.change(.listening)
        call.chooseRoute("列出会话")
        precondition(call.routes.stage == .picking && call.routes.candidates.count == 24)
        for place in [11,17,24] {
            call.chooseRoute("第\(place)个")
            precondition(call.routes.stage == .proposed && call.routes.destination?.key == wide[place-1].key,String(place))
            call.chooseRoute("撤回")
            precondition(call.routes.stage == .picking && call.routes.candidates.count == 24)
        }
        say(call,"第十一条")
        precondition(call.routes.destination?.key == wide[10].key)
        say(call,"撤回")
        call.chooseRoute("第25个")
        precondition(call.routes.stage == .picking && call.routes.destination == nil && call.routes.message.contains("没有这个序号"))
        say(call,"取消")
        precondition(!call.routes.holding)
        // Outside a selection a number is talk, and is sent as talk.
        let sent=call.forwarded
        say(call,"第十一个测试挂了。")
        precondition(!call.routes.holding && call.forwarded == sent+1)
    }

    /// "First draft, then an asynchronous second hearing", replayed on
    /// made-up sentences: `say` is the first recogniser's text, and
    /// `secondHearing` is what the second one returned, whenever it returns.
    private static func doubts(_ call:Conversation) {
        // With no audio to hear again (the default in this run), a doubtful
        // control sentence is answered here at once. Nothing is sent.
        var sent=call.forwarded
        say(call,"切到ATV的海港排班")
        precondition(!call.checking && call.routes.stage == .tools && call.routes.destination == nil)
        precondition(call.forwarded == sent && call.me.isEmpty)
        say(call,"取消")
        // With audio: held on this Mac, then settled by the second hearing.
        // While it waits, the reply an earlier turn left is not shown with it.
        call.replaysSecondHearing=true
        say(call,"换个声音")
        say(call,"取消")
        precondition(call.tonePicker == nil && call.reply.contains("没有换"))
        let line=call.turn
        say(call,"切到ATV的海港排班")
        precondition(call.checking && call.turn == line+1 && call.forwarded == sent)
        precondition(!call.routes.holding && !call.showRoute && call.routes.destination == nil)
        precondition(call.reply.isEmpty && call.question == nil && call.answerNote.isEmpty && !call.localCheck)
        call.secondHearing("切到 AGY 的海港排班",line:call.turn)
        precondition(!call.checking && call.routes.destination?.key == "agy:s-1")
        precondition(call.forwarded == sent && call.me.isEmpty)
        say(call,"取消")
        // It failed or ran out of time: a local question about the tool, no guess.
        say(call,"七到AJ外的海港排班")
        precondition(call.checking)
        call.secondHearing(nil,line:call.turn)
        precondition(!call.checking && call.routes.stage == .tools && call.routes.destination == nil && call.forwarded == sent)
        say(call,"取消")
        // Heard again it is clear, and names a tool that may not be read: it stops there.
        say(call,"切到ATV的海港排班")
        call.secondHearing("切到 Claude Code 的海港排班",line:call.turn)
        precondition(!call.routes.holding && call.routes.message.contains("没有授权") && call.forwarded == sent)
        // Heard again it reads like talk. It was held as a possible move and
        // names a destination, so neither hearing is passed on: a short word
        // from this Mac, and nothing else.
        say(call,"青岛海港排班那个绘画")
        precondition(call.checking && call.forwarded == sent)
        call.secondHearing("聊到海港排班那个绘画",line:call.turn)
        precondition(!call.checking && call.forwarded == sent && !call.showRoute && !call.routes.holding)
        precondition(call.localCheck && call.reply.contains("没有发送"))
        // The user simply goes on. The next sentence was never held, so it
        // is sent as usual, and nothing of the held one is merged into it.
        say(call,"那我们接着聊接口。")
        precondition(call.forwarded == sent+1 && call.me == "那我们接着聊接口。" && !call.checking)
        sent=call.forwarded
        // Held, then heard again as a refusal that still names the place:
        // cancelled here, and neither sentence reaches the paired conversation.
        say(call,"切到 ATV 的海港排班")
        precondition(call.checking && call.forwarded == sent)
        call.secondHearing("先别切到之前排班的那一条。",line:call.turn)
        precondition(!call.checking && call.forwarded == sent && !call.routes.holding && !call.showRoute)
        precondition(call.localCheck && call.reply == "好，不切换。")
        say(call,"那先说说测试的事。")
        precondition(call.forwarded == sent+1 && call.me == "那先说说测试的事。")
        sent=call.forwarded
        // An answer for a sentence that a newer one has replaced is dropped,
        // and the newer one carries nothing of it.
        say(call,"切到ATV的海港排班")
        var old=call.turn
        say(call,"先说说别的。")
        precondition(!call.checking && call.forwarded == sent+1 && call.me == "先说说别的。")
        call.secondHearing("切到 AGY 的海港排班",line:old)
        precondition(!call.routes.holding && !call.showRoute && call.forwarded == sent+1 && call.me == "先说说别的。")
        sent=call.forwarded
        // "取消" lets go of the waiting sentence, and is not sent either.
        say(call,"切到ATV的海港排班")
        old=call.turn
        say(call,"取消")
        precondition(!call.checking && call.forwarded == sent && call.localCheck && !call.routes.holding)
        call.secondHearing("切到 AGY 的海港排班",line:old)
        precondition(!call.routes.holding)
        // So does an interruption, and so does a mute.
        say(call,"切到ATV的海港排班")
        old=call.turn
        call.interrupt()
        call.secondHearing("切到 AGY 的海港排班",line:old)
        precondition(!call.checking && !call.routes.holding && call.forwarded == sent)
        say(call,"切到ATV的海港排班")
        old=call.turn
        call.mute()
        call.secondHearing("切到 AGY 的海港排班",line:old)
        precondition(call.stage == .muted && !call.checking && !call.routes.holding && call.forwarded == sent)
        call.change(.listening)
        call.replaysSecondHearing=false
    }

    /// A call that is choosing or previewing a session, and the lock signal.
    private static func apart(_ call:Conversation) {
        let sent=call.forwarded
        // Confirmed preview, option on, then the signal: this call gets no
        // restricted standby. The microphone closes, the selection stays
        // apart, and no title stays on the screen.
        call.allowLockWake(true)
        say(call,"下一个")
        say(call,"确认")
        precondition(call.routes.stage == .held && call.lockWake)
        let line=call.turn
        call.away(.screenLocked)
        precondition(call.stage == .muted && !call.guarded && call.routes.holding && !call.showRoute)
        say(call,"小K小K")
        say(call,"接着说刚才那份排班")
        precondition(call.stage == .muted && call.turn == line && call.forwarded == sent)
        // Back at the desk, by the user's own click: still apart, until an explicit way out.
        call.desk(open:true)
        call.change(.listening)
        say(call,"接着说刚才那份排班")
        precondition(call.routes.holding && call.forwarded == sent && call.me.isEmpty)
        say(call,"回到原会话")
        precondition(!call.routes.holding)
        // The option turned off during restricted standby: the microphone
        // closes at once, and nothing reopens it.
        call.away(.screenLocked)
        precondition(call.stage == .standby && call.guarded)
        call.allowLockWake(false)
        precondition(call.stage == .muted && !call.lockWake && call.guarded)
        say(call,"小K小K")
        call.desk(open:true)
        precondition(call.stage == .muted && call.guarded)
        call.confirmDesk(protectedDataAvailable:true)
        precondition(!call.guarded && call.stage == .muted)
        call.change(.listening)
    }

    // MARK: The owner-only boundary, on made-up frames

    private final class Tally {
        var recognised = 0
        var asked = 0
        var sent = [String]()
        var gate: OwnerGate?
    }

    static func owner() async {
        let voiced=VoiceFrames(rate:16000,samples:(0..<32000).map{Float(sin(Double($0)*0.05))*0.2})
        let longer=VoiceFrames(rate:16000,samples:[Float](repeating:0.05,count:40000))
        let brief=VoiceFrames(rate:16000,samples:[Float](repeating:0.1,count:4000))
        let tally=Tally()
        func relay(_ gate:OwnerGate,_ frames:VoiceFrames) async -> OwnerGate.Outcome {
            await gate.relay(frames,recognise:{ _ in
                tally.recognised += 1
                return "模拟转写"
            },send:{ words in tally.sent.append(words) })
        }
        // An ordinary call is untouched, and nobody is asked who is speaking.
        let open=OwnerGate(mode:.everyone,verifier:{ _ in
            tally.asked += 1
            return OwnerVerdict.other
        })
        var outcome=await relay(open,brief)
        precondition(outcome == .passed && tally.recognised == 1 && tally.sent == ["模拟转写"] && tally.asked == 0)
        // Owner only: checked first, and only the owner's segment goes on.
        let strict=OwnerGate(mode:.ownerOnly,verifier:{ frames in
            tally.asked += 1
            return frames.samples.count == 32000 ? OwnerVerdict.owner : OwnerVerdict.other
        })
        outcome=await relay(strict,voiced)
        precondition(outcome == .passed && tally.recognised == 2 && tally.sent.count == 2 && tally.asked == 1)
        outcome=await relay(strict,brief)
        precondition(outcome == .refused(.tooShort) && tally.asked == 1)
        outcome=await relay(strict,longer)
        precondition(outcome == .refused(.stranger) && tally.asked == 2)
        outcome=await relay(OwnerGate(mode:.ownerOnly,verifier:{ _ in OwnerVerdict.notEnrolled }),voiced)
        precondition(outcome == .refused(.notEnrolled))
        outcome=await relay(OwnerGate(mode:.ownerOnly,verifier:{ _ in throw MindFailure.timeout }),voiced)
        precondition(outcome == .refused(.unavailable))
        outcome=await relay(OwnerGate(mode:.ownerOnly,verifier:nil),voiced)
        precondition(outcome == .refused(.unavailable))
        // The call moved on while the verifier was thinking: its answer is old.
        let late=OwnerGate(mode:.ownerOnly,verifier:{ _ in
            tally.gate?.renew()
            return OwnerVerdict.owner
        })
        tally.gate=late
        outcome=await relay(late,voiced)
        precondition(outcome == .refused(.stale))
        tally.gate=nil
        // Nothing that was refused ever reached the recogniser or the sender.
        precondition(tally.recognised == 2 && tally.sent.count == 2)
    }
}
