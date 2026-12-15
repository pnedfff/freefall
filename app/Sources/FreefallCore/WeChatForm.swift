import Foundation

/// Parse a *suggestion*, never a permission to open a chat. The user can correct the
/// name in the form window before starting the local, single-conversation lookup.
public struct WeChatForm: Equatable, Sendable {
    public let contact: String

    public init?(_ command: String) {
        let input = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.count <= 2_000,
              input.range(of: "微信|wechat", options: [.regularExpression, .caseInsensitive]) != nil,
              input.range(of: "文件|附件|表格|填表|填一下|帮我填|报名表|登记表|申请表|[.](?:xlsx|docx)|发[给来过].{0,12}表", options: [.regularExpression, .caseInsensitive]) != nil,
              !input.hasPrefix("输入"), !input.hasPrefix("请输入") else { return nil }
        let text = input.replacingOccurrences(of: "wechat", with: "微信", options: .caseInsensitive)
            .replacingOccurrences(of: #"^(?:请|帮我|查看|看看|看一下|看下|找一下|把|用|填一下|填好|填|找|给|\s)+"#, with: "", options: .regularExpression)
        let patterns = [
            #"微信(?:里面|上面|里|上|中)?(?:的)?\s*[:：]?\s*(?:搜索|查找|找到|找|联系人)?\s*[“「『"]([^”」』"\n]{1,40})[”」』"]"#,
            #"微信(?:里面|上面|里|上|中)?(?:的)?\s*[:：]?\s*(?:搜索|查找|找到|找|联系人)?\s*([^，。！？、,;；\n]{1,40}?)(?:刚才|刚刚|昨天|今天|最近|刚|又)?(?:给我)?(?:发来|发给|发过|发我|发的|传来|传给|传的|寄来|寄给)"#,
            #"(?:^|，|,)\s*([^，。！？、,;；\n]{1,40}?)(?:从|在|通过|用)?微信(?:上|里)?(?:给我)?(?:发|传)"#,
            #"微信(?:里|上)?(?:的)?[：:]?\s*(?:联系人)?\s*([^，。！？、,;；\n]{1,40}?)(?:的聊天|的会话|的附件|的文件|的表格|的报名表|的登记表)"#
        ]
        if text.contains("文件传输助手") { contact = "文件传输助手"; return }
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let hit = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(hit.range(at: 1), in: text) else { continue }
            let value = text[range].trimmingCharacters(in: CharacterSet(charactersIn: " 「」『』“”\""))
            if ["上", "里", "中"].contains(value) { continue }
            contact = Self.validContact(value) ? value : ""
            return
        }
        contact = ""
    }

    public static func validContact(_ name: String) -> Bool {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean == name, (1...40).contains(clean.count),
              !["我", "他", "她", "有人", "对方", "聊天", "联系人", "刚", "刚刚", "刚才", "昨天", "今天", "最近", "里", "上", "中", "给我", "发给我", "收到", "最新"].contains(clean),
              clean.rangeOfCharacter(from: .controlCharacters) == nil,
              clean.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\\u{2028}\u{2029}")) == nil else { return false }
        return true
    }

    /// Leave the original command on the local intake screen; prepare a separate,
    /// editable instruction for sharing so the chat name isn't sent by default.
    public static let shareInstruction = "请根据我提供的资料填写表格，没有明确依据或内容冲突的字段留空。"
}

/// Only visible file cards are candidates. The locator stays with the native client;
/// no window id, chat metadata, or original URL is included in the model request.
public struct WeChatAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let detail: String
    public var kind: String { (name as NSString).pathExtension.lowercased() }
    public var isTemplate: Bool { ["xlsx", "docx"].contains(kind) }
    public static let extensions = Set(["xlsx", "docx", "pdf", "txt", "md", "csv"])

    public init?(name: String, detail: String = "") {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= 240, !name.hasPrefix("."), !name.hasPrefix("~$"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:\u{202e}\u{202d}\u{2066}\u{2067}\u{2068}\u{2069}")) == nil,
              Self.extensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
        self.id = UUID()
        self.name = name
        self.detail = detail
    }
}
