import Foundation

/// The order is fixed for the lifetime of a shortlist: a new sidebar sort
/// must not silently turn “the second one” into a different destination.
struct CallAddress: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    /// Which tool the session lives in. A list without the field is Codex.
    let tool: SessionTool
    /// The same ID can exist in two tools, so identity always carries the tool.
    var key: String { tool.rawValue + ":" + id }

    init(id: String, title: String, tool: SessionTool = .codex) {
        self.id = id
        self.title = title
        self.tool = tool
    }

    private enum CodingKeys: String, CodingKey { case id, title, tool }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        guard let raw = try box.decodeIfPresent(String.self, forKey: .tool) else { tool = .codex; return }
        // An unknown tool refuses the list. It is never filed under another tool.
        guard let known = SessionTool.named(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .tool, in: box, debugDescription: "tool")
        }
        tool = known
    }

    /// A title that can be shown and read aloud as it is. Anything else is
    /// hidden, never repaired: control and direction marks, private-use or
    /// unassigned code points, nothing to say, or too long.
    var presentable: Bool {
        !TurnText.key(title).isEmpty && title.utf8.count <= 340 &&
        !title.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) ||
            [.privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
        }
    }

    /// `current` is an identity (`key`), tool included.
    static func accepted(_ list:[Self], current:String) -> Bool {
        guard (1...24).contains(list.count), Set(list.map(\.key)).count==list.count,
              list.contains(where:{$0.key==current}),
              SessionTool.allCases.allSatisfy({ tool in list.filter{$0.tool==tool}.count <= 10 }) else {return false}
        return list.allSatisfy { item in
            !item.id.isEmpty && item.id.utf8.count <= 96 &&
            item.id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }
            && item.presentable
        }
    }
}

enum RoutePhrase:Equatable {
    case previous, next, back, list, cancel, confirm, ordinal(Int), topic(String), last, again, tools, undo, none

    static let leads = ["小k","麻烦你","请你","你帮我","请","帮我","我想"]
    static let prefixes = ["把对话转到","切换到","切换至","给我切到","帮我转到","把我转到","转接到","换到","切到","切去","切回","回到","帮我找","转到","换成"]

    /// A step through a list, as opposed to a topic that has to be matched.
    var isMove:Bool {
        switch self {
        case .previous, .next, .ordinal, .last, .list, .tools: return true
        default: return false
        }
    }
    /// How a count below 100 is said or spelled out: "十一", "一十一".
    private static func counts(_ n:Int)->[String] {
        let units=["","一","二","三","四","五","六","七","八","九"]
        switch n {
        case 0: return ["零"]
        case 1...9: return [units[n]]
        case 10: return ["十","一十"]
        case 11...19: return ["十"+units[n-10],"一十"+units[n-10]]
        default: return [units[n/10]+"十"+units[n%10]]
        }
    }
    /// The verb of moving that a key begins with, once the leads are gone.
    /// To look for something is such a verb only when the sentence ends by
    /// naming a session: "帮我找…的对话" asks for one, while "帮我找这段
    /// 代码的问题" and "帮我找出哪个测试会失败" are searches of another kind.
    ///
    /// Dictation also writes that last "会话" as "绘画". It is read as a
    /// session only inside the whole structure "找 … 聊/讨论 … 那个/那条/的
    /// 绘画": something that was talked about, and then pointed at. "帮我
    /// 找孩子的绘画" has no such talk in it and stays a painting; so does
    /// "帮我找刚才聊的绘画", where nothing stands between the two.
    static func verb(in k:String)->String? {
        if let move=prefixes.first(where:k.hasPrefix) {return move}
        guard !k.hasPrefix("找出") else {return nil}
        let named=["那个会话","那条会话","那个对话","那条对话","的会话","的对话"].contains(where:k.hasSuffix)
        guard named || k.range(of:"^(?:找一下|找找|找下|找)"+talked+#"(?![区组天室]).+(?:那个|那条|的)绘画$"#,options:.regularExpression) != nil else {return nil}
        return ["找一下","找找","找下","找"].first(where:k.hasPrefix)
    }
    /// "刚才聊", "之前讨论过": the words that open what was talked about.
    private static let talked = #"(?:刚才|刚刚|之前|上次|昨天|今天|前面)?(?:我们|咱们)?(?:聊|讨论)(?:过|到|了)?"#
    /// "刚才聊…的那个": words that point at a session without a verb of moving.
    static func pointsAtSession(_ key:String)->Bool {
        key.range(of:#"^(?:刚才|刚刚|之前|上次|昨天|今天)?聊|(?:那个|那条|会话|对话)$"#,options:.regularExpression) != nil
    }

    static func parse(_ sentence:String, selecting:Bool)->Self {
        var k = TurnText.key(sentence)
        guard !k.isEmpty else { return .none }
        for lead in leads where k.hasPrefix(lead) {
            k.removeFirst(lead.count)
        }
        if selecting {
            if k.range(of:#"^(?:那就|那|还是|算了)?(?:先|暂时)?(?:别|不要|不必|不用|不)(?:再)?(?:换|切|切换|转|转接|跳转|切过去|换过去)(?:会话|对话)?(?:了|吧|啦)?$"#,options:.regularExpression) != nil {return .cancel}
            if ["别换","别切了","不切","不用切","取消","退回去","算了","不用了","回原会话","回到原会话","保持当前会话"].contains(k) {return .cancel}
            if ["确认","确认切换","确认转接","就这个","切吧","就这条","可以切换"].contains(k) {return .confirm}
            if ["再说一遍","重说","再念一遍","再听一遍","有哪些","再来一次"].contains(k){return .again}
            if ["撤回","撤销","撤回一步","返回上一步","回到上一步","回上一步","退一步","退回上一步","上一步"].contains(k) {return .undo}
        }
        if ["切换工具","换个工具","换工具","换一个工具","选择工具","选工具","工具列表","有哪些工具","切换到别的工具","换别的工具"].contains(k) {return .tools}
        // Restrict the homophone repair to the navigation grammar. No global
        // substitution in free-form Chinese, quoted code or dictated content.
        if ["再上一个","再上一条","上一条","上一个","上一个会话","上一条会话","上一个对话","前一个","切到上一个","上一个吧",
            "切到上一条","前一个会话","切回上一个","上一段对话","往上一个","上个会话"].contains(k){return .previous}
        if ["再下一个","再下一条","下一条","下一个","下一个会话","下一条会话","下一个对话","后一个","切到下一个","下一个吧",
            "切到下一条","后一个会话","下一段对话","往下一个","下个会话"].contains(k){return .next}
        if ["切回去","切回原会话","回到原会话","返回刚才的会话","切回之前的会话","切回刚才那个","回刚才那个","回原会话"].contains(k) {return .back}
        if ["最近的会话","最近的对话","换个会话","换个对话","换会话","切换会话","切换绘画","切换对话",
            "看看最近的会话","查看会话列表","列出会话","打开会话列表","转接会话","切个会话"].contains(k){return .list}
        // "换个会话", which dictation often writes as "换个绘画". The whole
        // sentence and nothing more: "换个绘画风格" is talk about painting.
        if k.range(of:#"^(?:换|切换)(?:个|一个|一下)?(?:会话|对话|绘画)(?:吧|呗|啊|呀)?$"#,options:.regularExpression) != nil {return .list}
        if k.hasPrefix("不要") || k.hasPrefix("别") || k.hasPrefix("先不") || k.hasPrefix("不想") {return .none}
        let navigation = verb(in:k)
        let ending = ["那个会话","那条会话","那个对话","那条对话","的会话","的对话","会话","对话"].first(where:k.hasSuffix)
        if navigation == nil && !selecting {
            guard ending != nil, ["上一个","下一个","上一条","下一条","第","刚才聊","之前聊"].contains(where:k.hasPrefix) else {return .none}
        }
        if let navigation {
            if ["换成","回到"].contains(navigation), ending==nil, !selecting {return .none}
            k.removeFirst(navigation.count)
            // "找之前讨论过…的那条会话": what was talked about is the topic.
            if navigation.hasPrefix("找"), let opening=k.range(of:"^"+talked,options:.regularExpression) {k.removeSubrange(opening)}
        }
        if let last = ["吧","就行","就好"].first(where:k.hasSuffix){k.removeLast(last.count)}
        for prefix in ["我选","就选","我要","选第","选","就是","那个聊","刚才聊的","之前聊的","刚才聊","之前聊","关于","聊"] where k.hasPrefix(prefix) {
            k.removeFirst(prefix.count)
            if prefix=="选第" {k.insert("第",at:k.startIndex)}
        }
        if let suffix = ["的那个会话","的那条会话","的那个对话","的那条对话","的那个绘画","的那条绘画","那条绘画",
                         "那个会话","那条会话","那个对话","那条对话","的会话","的对话","的绘画","那个绘画","的那个","的那条","会话","对话","绘画"].first(where:k.hasSuffix) {
            k.removeLast(suffix.count)
        }
        if k.isEmpty {return .list}
        if ["上一个","上一条","上个","上面那个","前一个"].contains(k) {return .previous}
        if ["下一个","下一条","下个","下面那个","后一个"].contains(k) {return .next}
        if ["最后一条","最后一个","末尾那个"].contains(k) {return .last}
        // A place in a list. Digits arrive here already spelled out by
        // `TurnText.key`, so "第11个" and "第十一个" are the same. A bare
        // number counts up to the 24 entries one catalogue may hold; with
        // "第" any number is a place, so that one beyond the list is turned
        // down as a place instead of being searched for as a title. Whether
        // the place is on the list that is shown is for the caller to check.
        if k.count <= 8 {
            for n in 0...99 {
                for name in counts(n) {
                    if ["第"+name,"第"+name+"个","第"+name+"条","第"+name+"项","第"+name+"个选项","第"+name+"种"].contains(k) {return .ordinal(n)}
                    if (1...24).contains(n), [name,name+"号",name+"号选项"].contains(k) {return .ordinal(n)}
                }
            }
        }
        if ["前者","第一个就好","前面那个"].contains(k) {return .ordinal(1)}
        if ["后者","第二个就好"].contains(k) {return .ordinal(2)}
        if selecting {return .topic(k)}
        if (k.contains("上一") || k.contains("下一")) && ending==nil {return .none}
        // A change of file, tab, colour or song is not a thread transfer.
        if ending == nil && ["窗口","标签页","歌曲","首歌","文件","文件夹","模式","音色","背景","字体"].contains(where:k.hasSuffix) {return .none}
        return .topic(k)
    }
}
