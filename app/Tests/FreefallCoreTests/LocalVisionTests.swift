import Testing
@testable import FreefallCore

@Suite struct LocalVisionTests {
    let local = LocalVision.providerName

    @Test func namesAndSpecAreExact() {
        #expect(local == "本机识屏")
        #expect(LocalVision.model == "zh")
        #expect(LocalVision.brainSpec == "vision:zh")
        #expect(LocalVision.tryPhrase == "查找 搜索")
        #expect(LocalVision.examples == ["查找 搜索", "点击 搜索", "向下滚动", "输入 你好"])
        // Whatever the model field holds, the local provider is vision:zh.
        #expect(LocalVision.spec(provider: local, model: "") == "vision:zh")
        #expect(LocalVision.spec(provider: local, model: "gpt-6-luna") == "vision:zh")
        #expect(LocalVision.defaultModel(provider: local) == "zh")
        // Cloud providers keep their own spec and default.
        #expect(LocalVision.spec(provider: "OpenAI", model: "gpt-6-luna") == "openai:gpt-6-luna")
        #expect(LocalVision.defaultModel(provider: "Anthropic") == BrainLaunch.provider(named: "Anthropic").defaultModel)
    }

    @Test func theNameMustMatchExactly() {
        #expect(LocalVision.isLocal("本机识屏"))
        for other in ["本机识屏 ", "本机", "Local", "vision", "", "OpenAI"] { #expect(!LocalVision.isLocal(other)) }
    }

    @Test func itIsTheDefaultAndListedOnce() {
        #expect(LocalVision.providerNames.first == local)
        #expect(LocalVision.providerNames.filter { $0 == local }.count == 1)
        for p in BrainLaunch.providers { #expect(LocalVision.providerNames.contains(p.name)) }
        // Nothing stored, or something unknown, is the local provider, never a cloud one.
        #expect(LocalVision.canonical(nil) == local)
        #expect(LocalVision.canonical("") == local)
        #expect(LocalVision.canonical("NoSuchProvider") == local)
        #expect(LocalVision.canonical(local) == local)
        // A cloud provider picked on purpose stays picked.
        #expect(LocalVision.canonical("OpenAI") == "OpenAI")
        #expect(LocalVision.canonical("anthropic") == "Anthropic")
        #expect(LocalVision.canonical("Demo") == "Demo")
    }

    @Test func itNeverTouchesTheKeychain() {
        #expect(LocalVision.keyAccount(provider: local) == nil)
        #expect(LocalVision.keyAccounts(provider: local).isEmpty)
        #expect(LocalVision.keyAccount(provider: "OpenAI") == "OPENAI_API_KEY")
        #expect(LocalVision.keyAccounts(provider: "OpenAI") == BrainLaunch.keyAccounts)
        #expect(LocalVision.keyAccount(provider: "Demo") == nil)
    }

    @Test func modesAndLive() {
        #expect(LocalVision.effectiveMode(requested: .dryRun, provider: local, driveConsent: true) == .dryRun)
        #expect(LocalVision.effectiveMode(requested: .background, provider: local, driveConsent: false) == .background)
        #expect(LocalVision.effectiveMode(requested: .drive, provider: local, driveConsent: true) == .drive)
        #expect(LocalVision.effectiveMode(requested: .drive, provider: local, driveConsent: false) == .background)
        // Demo stays a dry run; it is not the local provider.
        #expect(LocalVision.effectiveMode(requested: .drive, provider: "Demo", driveConsent: true) == .dryRun)
        #expect(LocalVision.scripted(provider: "Demo"))
        #expect(!LocalVision.scripted(provider: local))
        // Live is for cloud models the user picked; never the local provider.
        #expect(!LocalVision.allowsLive(provider: local))
        #expect(!LocalVision.allowsLive(provider: "Demo"))
        #expect(!LocalVision.allowsLive(provider: "Local"))
        #expect(LocalVision.allowsLive(provider: "Gemini"))
        #expect(LocalVision.allowsLive(provider: "OpenAI"))
    }

    @Test func onlyStartsItsOwnBrainOnThisMac() {
        let url = "ws://127.0.0.1:8765/v1/session"
        // No Keychain read, and the "start automatically" switch does not matter.
        for auto in [true, false] {
            #expect(LocalVision.connectPlan(provider: local, model: "zh", brainURL: url, autoStart: auto)
                == .start(spec: "vision:zh", readsKeychain: false, port: 8765))
        }
        #expect(LocalVision.connectPlan(provider: local, model: "zh", brainURL: "ws://localhost:9001/v1/session", autoStart: true)
            == .start(spec: "vision:zh", readsKeychain: false, port: 9001))
        // A remote brain is refused, not used.
        guard case .refuse(let why) = LocalVision.connectPlan(provider: local, model: "zh", brainURL: "wss://brain.example.com/v1/session", autoStart: true) else {
            Issue.record("a remote brain must be refused")
            return
        }
        #expect(why.contains("本机识屏"))
        // Cloud providers keep what they did before.
        #expect(LocalVision.connectPlan(provider: "OpenAI", model: "gpt-6-luna", brainURL: url, autoStart: true)
            == .start(spec: "openai:gpt-6-luna", readsKeychain: true, port: 8765))
        #expect(LocalVision.connectPlan(provider: "OpenAI", model: "gpt-6-luna", brainURL: url, autoStart: false) == .useAsIs)
        #expect(LocalVision.connectPlan(provider: "OpenAI", model: "gpt-6-luna", brainURL: "wss://brain.example.com/v1/session", autoStart: true) == .useAsIs)
    }

    @Test func aPortSomeoneElseHoldsIsAnError() {
        let why = LocalVision.refusal(provider: local, startedByApp: false, port: 8765)
        #expect(why?.contains("8765") == true)
        #expect(LocalVision.refusal(provider: local, startedByApp: true, port: 8765) == nil)
        // Cloud providers may use a brain the user runs.
        #expect(LocalVision.refusal(provider: "OpenAI", startedByApp: false, port: 8765) == nil)
    }

    @Test func theOpenSessionMustBeTheLocalReader() {
        #expect(LocalVision.refusal(provider: local, startedByApp: true, sessionProvider: "vision:zh") == nil)
        #expect(LocalVision.refusal(provider: local, startedByApp: true, sessionProvider: "openai:gpt-6-luna") != nil)
        #expect(LocalVision.refusal(provider: local, startedByApp: true, sessionProvider: "fake:demo") != nil)
        #expect(LocalVision.refusal(provider: local, startedByApp: true, sessionProvider: nil) != nil)
        #expect(LocalVision.refusal(provider: local, startedByApp: false, sessionProvider: "vision:zh") != nil)
        #expect(LocalVision.refusal(provider: "OpenAI", startedByApp: false, sessionProvider: "openai:gpt-6-luna") == nil)
    }

    @Test func onlyAnIdleLocalSessionCloses() {
        #expect(LocalVision.closesWhenIdle(provider: local, live: false, working: false))
        #expect(!LocalVision.closesWhenIdle(provider: local, live: false, working: true))
        #expect(!LocalVision.closesWhenIdle(provider: local, live: true, working: false))
        #expect(!LocalVision.closesWhenIdle(provider: "OpenAI", live: false, working: false))
    }

    @Test func dictatedCommandsGetTheirSpaceBack() {
        #expect(LocalVision.spaced("点击搜索") == "点击 搜索")
        #expect(LocalVision.spaced("查找搜索。") == "查找 搜索")
        #expect(LocalVision.spaced("输入你好") == "输入 你好")
        #expect(LocalVision.spaced("输入 你好") == "输入 你好")
        #expect(LocalVision.spaced(" 向下滚动 ") == "向下滚动")
        #expect(LocalVision.spaced("点击") == "点击")
        #expect(LocalVision.spaced("") == "")
        // Every example survives unchanged.
        for e in LocalVision.examples { #expect(LocalVision.spaced(e) == e) }
    }

    @Test func hintsArePlainChinese() {
        #expect(LocalVision.hint(provider: local).contains("无需 API Key"))
        #expect(LocalVision.hint(provider: "OpenAI") == BrainLaunch.provider(named: "OpenAI").keyHint)
        #expect(LocalVision.hint(provider: "Demo").contains("预演"))
    }
}

@Suite struct LocalDraftTests {
    func issue(_ text: String) -> String? { LocalVision.draftIssue(text, provider: LocalVision.providerName) }

    @Test func unsupportedTasksStayInTheDraft() {
        for request in ["帮我读一下文件，填好这张表", "打开聊天再看文档", "查找 报表，然后点击下载",
                        "点击 搜索\n输入 你好", "请查找", "输入", "查找" + String(repeating: "甲", count: 49), "输入 " + String(repeating: "甲", count: 254)] {
            #expect(issue(request) != nil)
            #expect(LocalVision.draftIssue(request, provider: "Local") == nil)
            #expect(LocalVision.draftIssue(request, provider: "OpenAI") == nil)
        }
    }

    @Test func supportedVerbsAndLiteralInputArePreserved() {
        for request in LocalVision.examples + ["请点击搜索。", "请 定位 设置", "点按「主页」", "找到报表！",
                                               "上滑", "下滑", "向上滚动", "查找「你好，然后点击下一页」", "输入 你好，然后点击下一页。", "输入，"] {
            #expect(issue(request) == nil)
        }
    }
}
