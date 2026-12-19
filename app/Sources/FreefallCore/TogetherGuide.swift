import Foundation

/// Every example is a normal local instruction. Choosing one only edits
/// a draft; the guide has no reference to the microphone or the executor.
public enum TogetherGuide: String, CaseIterable, Sendable {
    case tab = "找回网页"
    case locate = "先找再点"
    case carry = "摘录文字"
    case revise = "中途改口"
    case stack = "连续插队"

    public var command: String {
        switch self {
        case .stack: return "切到浏览器，查找搜索"
        case .tab: return "打开浏览器的项目看板网页"
        case .locate: return "查找 搜索"
        case .carry: return "把选中的文字放到备忘录"
        case .revise: return "切到日历，查找今天"
        }
    }

    public var directions: String {
        switch self {
        case .stack: return "在任务进行中或等你确认时，输入临时任务，点「插队」。还可以再插一件，做完会按相反顺序回来。点待续任务旁的 × 可以跳过它。"
        case .tab: return "把「项目看板」换成已打开的标签名。只切换到唯一匹配的标签，不新开网页。"
        case .locate: return "把「搜索」换成屏幕上看得见的按钮名。标出位置后，说「点它」，核对后再确认。"
        case .carry: return "先在备忘录里点好输入位置，再回原应用选一段文字。核对内容后再确认。"
        case .revise: return "先打开日历。找到「今天」后，接着说「改成明天」。说「等一下」可以暂停。"
        }
    }

    public static func suggested(for app: TogetherApp?) -> Self {
        guard let app else { return .tab }
        if TogetherApps.isBrowser(app) { return .tab }
        switch app.bundleID?.lowercased() {
        case "com.tencent.xinwechat", "com.tencent.weworkmac": return .carry
        case "com.apple.ical": return .revise
        default: return .locate
        }
    }

    public static let answer = "我能切应用、找标签、定位按钮、滚动、摘录文字。临时有事可以插队，点击和输入会先问你。"

    /// Only the entire question is a help request. “输入 你能做什么”
    /// must remain literal text, and help must never be a confirmation.
    public static func isQuestion(_ request: String) -> Bool {
        let raw = request.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw == "?" || raw == "？" { return true }
        var text = TogetherApps.key(raw)
        for prefix in ["freefall", "请问一下", "请问", "告诉我", "请介绍一下"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if let particle = ["呢", "呀", "啊", "吗"].first(where: { text.hasSuffix($0) }) {
            text.removeLast(particle.count)
        }
        if ["帮助", "使用帮助", "怎么用", "怎么用你", "你怎么用", "试一试", "最佳实践", "指令示例", "我该怎么开始", "怎么开始",
            "有什么功能", "你有什么功能", "有哪些功能", "你有哪些功能", "你能帮我什么", "你能帮我些什么", "你有什么最佳实践", "有哪些最佳实践",
            "你有什么用", "你会什么", "入门", "help", "whatcanyoudo"].contains(text) { return true }
        if text.hasPrefix("你") { text.removeFirst() }
        guard let modal = ["可以", "能够", "能", "会"].first(where: { text.hasPrefix($0) }) else { return false }
        text.removeFirst(modal.count)
        if text.hasPrefix("帮我") { text.removeFirst(2) }
        if ["干嘛", "干啥", "做啥", "帮什么忙"].contains(text) { return true }
        guard text.hasPrefix("做") || text.hasPrefix("干") else { return false }
        text.removeFirst()
        for ending in ["事情", "任务", "工作", "事"] where text.hasSuffix(ending) {
            text.removeLast(ending.count)
            break
        }
        return ["什么", "些什么", "哪些", "那些", "点什么"].contains(text)
    }
}

extension TogetherSession {
    /// A permission fix may restore the failed tab request, never an
    /// earlier tab or a subsequent click/input that was dropped.
    func tabRequest(at i: Int) -> String? {
        guard case .browserTab(let title) = items[i].step else { return nil }
        let browser: String
        if i > 0, case .switchApp(let name) = items[i - 1].step { browser = name }
        else if let app = items[i].app, TogetherApps.isBrowser(app) { browser = app.name }
        else { browser = "浏览器" }
        let retry = "打开" + browser + "的「" + title + "」网页"
        let parsed = TogetherParser.parse(retry, voice: false).map(\.phrase)
        guard parsed == [.step(.switchApp(browser)), .step(.browserTab(title))] else { return nil }
        return retry
    }
}
