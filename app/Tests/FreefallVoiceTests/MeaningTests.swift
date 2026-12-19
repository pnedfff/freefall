import Foundation
import Testing
@testable import FreefallVoice

@Suite struct MeaningTests {
    @Test func noCodeOrInventedOperations() {
        for output in ["", "run /bin/zsh", "open 短信;send 李", "vol -30", "vol 105", "by +79",
                       "down 20", "up;down;up;down;up", "page;ask", "click", "back;\nup", "chat for me"] {
            #expect(throws: MindFailure.self) { try VoicePlan.parse(output) }
        }
    }
    @Test func dangerousOrAmbiguousPlansNeverExecuteTheirPrefix() throws {
        let c = VoiceContext(front: "浏览器")
        let pairs = [
            ("open 访达;click 删除","把缓存文件删除"), ("find 助理","替我看一下"), ("click 支付","点击支付"),
            ("open 终端","开终端"), ("dir 换一个","输入你好"), ("open 微信;put","给客户发微信"),
            ("back","切回上个应用"), ("last","把它再改改"), ("vol 100","调小一点"), ("vol 20","音量改成两百"),
            ("msg 小冬","跟他打个招呼"), ("copy","抓一份内容"), ("page;chat","给我总结这页")
        ]
        for (proposal, text) in pairs {
            let p = try VoicePlan.parse(proposal)
            #expect(VoiceBoundary.validated(p, spoken: text, context: c).key == "ask", "\(proposal) for \(text)")
        }
    }
    @Test func questionDoesNotOperate() throws {
        let plan = try VoicePlan.parse("vol 100")
        #expect(VoiceBoundary.validated(plan, spoken: "怎样改系统音量", context: .init()).key == "chat")
    }
    @Test func operationWordsInCopyAreNotCommands() throws {
        for (speech, proposal) in [("帮我翻译成西班牙文点击加入就行","click 加入"),
                                    ("请润色以下文字打开地图查看周边","open 地图"),
                                    ("帮我改写按下一首跳过本段","next")] {
            let plan = try VoicePlan.parse(proposal)
            #expect(VoiceBoundary.validated(plan, spoken: speech, context: .init()).key == "chat")
        }
        #expect(VoiceBoundary.validated(.init(.click,"翻译成英文"), spoken: "点翻译成英文", context: .init()).key == "click 翻译成英文")
    }

    @Test func changingAPlaceInTextIsNotAnApplicationHandoff() {
        let mode = VoiceContext(hasResult: true)
        let draft = VoicePlan(.last)
        #expect(VoiceDestination.bindTransfer(draft, spoken: "把见面位置挪到小广场", context: mode) == draft)
        #expect(VoiceDestination.bindTransfer(.init(.put), spoken: "写进不明应用", context: mode).key == "ask")
    }

    @Test func detoursDisambiguateNamesButDoNotTurnDenialsIntoRequests() {
        var mode = VoiceContext(previousApp: "照片", appNames: ["会议看板","看板"])
        mode.detour = true
        #expect(mode.namesIn("麻烦先切去会议看板再回来") == ["会议看板"])
        #expect(!mode.prompt("等下回来先帮我打开日历").contains("会议看板"))
        #expect(VoiceBoundary.validated(.init(.back), spoken: "我要先去一下会议看板，原来的留着", context: mode).key == "ask")
        #expect(VoiceBoundary.validated(.init(.click, "设置"), spoken: "先去会议看板点设置", context: mode).key == "ask")
        let twoWindows = VoicePlan([VoiceStep(.open, "会议看板"), VoiceStep(.down), VoiceStep(.open, "邮件")])
        #expect(VoiceBoundary.validated(twoWindows, spoken: "临时去会议看板看看下面的内容", context: mode).key == "ask")
        let app = VoicePlan(.open, "日历")
        #expect(VoiceBoundary.validated(app, spoken: "先别急，我想先看看日历", context: mode) == app)
        for denial in ["先别急着打开日历", "先别开日历，我先看一眼日历", "先别急，我想先别开日历", "别去日历，我要你别打开日历"] {
            #expect(VoiceBoundary.validated(app, spoken: denial, context: mode).key == "cancel")
        }
        mode.detour = false
        #expect(VoiceBoundary.validated(app, spoken: "先别急，我想先看看日历", context: mode).key == "cancel")
    }

    @MainActor @Test func extraVotesForInferredDesktopActionsNotForSimpleRequests() {
        #expect(VoiceReasoner.requiresCheck(.init(.open, "日历"), spoken: "周六要寄样品，先给我写个说明"))
        #expect(VoiceReasoner.requiresCheck(.init(.play), spoken: "我听不清，声音再大一点"))
        #expect(!VoiceReasoner.requiresCheck(.init(.open, "日历"), spoken: "有空吗，请帮我打开日历"))
        #expect(!VoiceReasoner.requiresCheck(.init(.down), spoken: "刚才那个动作再来一遍"))
    }

    @Test func repeatedEffectsRequireCounts() throws {
        let mode = VoiceContext(front: "浏览器", prior: "up")
        #expect(VoiceBoundary.validated(.init(.up,"2"), spoken: "同方向再来一次", context: mode).key == "up")
        #expect(VoiceBoundary.validated(.init(.down,"2"), spoken: "往下看两屏", context: mode).key == "down 2")
        let multi = try VoicePlan.parse("down 3;page")
        #expect(VoiceBoundary.validated(multi, spoken: "往下翻，读读这一页", context: mode).key == "down;page")
        #expect(VoiceBoundary.validated(.init(.msg,"小张"), spoken: "给小张约个时间，算了不用写了", context: mode).key == "cancel")
    }

    @Test func onlyCommittedAudioCanExecute() {
        var turn = SpokenTurn()
        let n = turn.reset()
        #expect(turn.receive("往", from: 0, to: 0.1, final: false, source: n) == .caption("往"))
        #expect(turn.receive("往上", from: 0, to: 0.2, final: false, source: n) == .caption("往上"))
        #expect(turn.receive("往下", from: 0, to: 0.6, final: true, source: n) == .sentence("往下"))
        #expect(turn.receive("往下", from: 0, to: 0.6, final: true, source: n) == .none)
        #expect(turn.receive("往下", from: 0.9, to: 1.4, final: true, source: n) == .sentence("往下"))
        #expect(turn.receive("停", from: 1.6, to: 1.8, final: false, source: n) == .stop)
        #expect(turn.receive("停止点击", from: 1.6, to: 2, final: true, source: n) == .none)
        turn.reset()
        #expect(turn.receive("确认", from: 2.0, to: 2.4, final: true, source: n) == .none)
    }
}
