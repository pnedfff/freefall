import Foundation

/// Pure rules for the key-free default provider "本机识屏" (brain spec
/// `vision:zh`, on-device OCR): no Keychain, no Live, and only a brain this
/// app started itself. They hold whether or not BrainLaunch lists the provider.
public enum LocalVision {
    public static let providerName = "本机识屏"
    public static let model = "zh"
    public static let brainSpec = "vision:zh"
    /// Everything it understands; one action per request.
    public static let examples = ["查找 搜索", "点击 搜索", "向下滚动", "输入 你好"]
    /// What the onboarding dry run asks for.
    public static let tryPhrase = "查找 搜索"
    /// A local session serves one request; once it has nothing left to do it
    /// closes (and stops capturing) after this long.
    public static let idleSeconds: Double = 15

    public static func isLocal(_ provider: String) -> Bool { provider == providerName }

    /// Reject unsupported drafts before the app hides the popover or starts capture.
    /// The provider still parses the original text and applies all action safety checks.
    public static func draftIssue(_ raw: String, provider: String) -> String? {
        guard isLocal(provider) else { return nil }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.unicodeScalars.count > 256 || text.rangeOfCharacter(from: .controlCharacters) != nil {
            return "请一次只写一条指令，单行不超过 256 字。"
        }
        if text.hasPrefix("请") { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if text.hasPrefix("输入") {
            return text.count > 2 ? nil : "请写出要输入的文字，例如「输入 你好」。"
        }
        while let last = text.last, "。！？".contains(last) { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        if ["向上滚动", "向下滚动", "上滑", "下滑"].contains(text) { return nil }
        for verb in ["查找", "找到", "定位", "点击", "点按"] where text.hasPrefix(verb) {
            let phrase = String(text.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
            let target = phrase.trimmingCharacters(in: CharacterSet(charactersIn: " “”。「」\""))
            guard !target.isEmpty else { return "请写出屏幕上可见的文字，例如「查找 搜索」。" }
            let normalized = target.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
            if normalized.unicodeScalars.count > 48 { return "目标文字太长。请只写要查找或点击的文字，最多 48 字。" }
            let quoted = (phrase.hasPrefix("「") && phrase.hasSuffix("」")) || (phrase.hasPrefix("“") && phrase.hasSuffix("”"))
                || (phrase.hasPrefix("\"") && phrase.hasSuffix("\""))
            if !quoted && target.range(of: #"[，,；;]\s*(?:再|然后|接着|并|帮我)|然后(?:点击|输入|打开|填|查找)"#,
                                       options: .regularExpression) != nil {
                return "一次只能做一步。请先查找目标，核对位置后再提交下一条指令。"
            }
            return nil
        }
        if ["文件", "文档", "填表", "表格"].contains(where: text.contains) {
            return "本机识屏不能跨应用读文件或填表。请先打开目标窗口，再用「查找」加上屏幕中可见的文字。"
        }
        return "本机识屏一次只做一步。请用「查找」「点击」「向下滚动」或「输入」开头。"
    }

    /// Picker order: the key-free default first.
    public static var providerNames: [String] {
        [providerName] + BrainLaunch.providers.map(\.name).filter { $0 != providerName }
    }

    /// A stored provider name as the app uses it. Anything unknown becomes
    /// the local default, never a cloud provider.
    public static func canonical(_ stored: String?) -> String {
        guard let stored, !isLocal(stored),
              let known = BrainLaunch.providers.first(where: { $0.name.lowercased() == stored.lowercased() })
        else { return providerName }
        return known.name
    }

    public static func defaultModel(provider: String) -> String {
        isLocal(provider) ? model : BrainLaunch.provider(named: provider).defaultModel
    }

    /// The brain's `--provider` value. The local provider is always `vision:zh`.
    public static func spec(provider: String, model: String) -> String {
        isLocal(provider) ? brainSpec : BrainLaunch.spec(provider: provider, model: model)
    }

    /// Keychain account of the provider's key. The local provider has none,
    /// so nothing asks the Keychain about it.
    public static func keyAccount(provider: String) -> String? {
        isLocal(provider) ? nil : BrainLaunch.provider(named: provider).keyAccount
    }

    /// Keychain accounts read for a brain started with `provider`.
    public static func keyAccounts(provider: String) -> [String] {
        isLocal(provider) || scripted(provider: provider) ? [] : BrainLaunch.keyAccounts
    }

    public static func scripted(provider: String) -> Bool {
        !isLocal(provider) && BrainLaunch.provider(named: provider).scripted
    }

    public static func effectiveMode(requested: InputMode, provider: String, driveConsent: Bool) -> InputMode {
        guard isLocal(provider) else {
            return BrainLaunch.effectiveMode(requested: requested, provider: provider, driveConsent: driveConsent)
        }
        return requested == .drive && !driveConsent ? .background : requested
    }

    /// Live streams the microphone and the screen to a cloud model: never with the local provider.
    public static func allowsLive(provider: String) -> Bool { !isLocal(provider) && !scripted(provider: provider) && provider != "Local" }

    /// One line under the model picker.
    public static func hint(provider: String) -> String {
        if isLocal(provider) { return "在这台 Mac 上识别屏幕文字：无需 API Key，画面只在本机处理。" }
        let p = BrainLaunch.provider(named: provider)
        switch p.vendor {
        case "openrouter": return "一个密钥可用多家模型：openrouter.ai/keys"
        case "ollama": return "通过 Ollama 在这台 Mac 上运行，无需密钥"
        case "fake": return "演示用脚本模型：无需密钥，不联网，只预演"
        default: return p.keyHint
        }
    }

    // MARK: - Which brain a session may use

    public enum ConnectPlan: Equatable, Sendable {
        /// Start (or reuse) the brain this app runs at a local port.
        case start(spec: String, readsKeychain: Bool, port: Int)
        /// A remote brain, or one the user runs: connect as it is.
        case useAsIs
        case refuse(String)
    }

    public static func connectPlan(provider: String, model: String, brainURL: String, autoStart: Bool) -> ConnectPlan {
        let local = BrainLaunch.localEndpoint(brainURL)
        if isLocal(provider) {
            // The "start automatically" switch is about other brains; this one is always ours.
            guard let ep = local else {
                return .refuse("本机识屏只使用这台 Mac 上由 Freefall 启动的服务。请在设置里把服务地址改回 \(Freefall.defaultBrainURL)。")
            }
            return .start(spec: brainSpec, readsKeychain: false, port: ep.port)
        }
        guard autoStart, let ep = local else { return .useAsIs }
        return .start(spec: spec(provider: provider, model: model), readsKeychain: true, port: ep.port)
    }

    /// Something answers at the port. Why the local provider must not use it, or nil when it may.
    public static func refusal(provider: String, startedByApp: Bool, port: Int) -> String? {
        guard isLocal(provider), !startedByApp else { return nil }
        return "端口 \(port) 不是本机识屏自己启动的服务，已拒绝连接。请重新预演。"
    }

    /// The session is open and reported its provider. Same question once more.
    public static func refusal(provider: String, startedByApp: Bool, sessionProvider: String?) -> String? {
        guard isLocal(provider) else { return nil }
        guard startedByApp else { return "本机服务已经退出，本机识屏不会改用别的服务。请重试。" }
        guard let reported = sessionProvider, reported == brainSpec else {
            return "连接到的不是本机识屏服务（对方是 \(sessionProvider ?? "未知")），已断开。"
        }
        return nil
    }

    /// Close an idle local session so the screen is not captured between requests.
    /// Cloud sessions and Live keep the connection they had.
    public static func closesWhenIdle(provider: String, live: Bool, working: Bool) -> Bool {
        isLocal(provider) && !live && !working
    }
}
