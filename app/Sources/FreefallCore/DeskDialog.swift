import Foundation

/// 「随声」: what one finished Mandarin sentence asks this Mac to do. This is
/// the language half and performs nothing: the app owns the microphone, the
/// confirmation card and every effect, and hands `accept` one whole sentence
/// at a time.
///
/// Rules it keeps:
/// - A command is the whole sentence ("请帮我打开一下浏览器"), never a word
///   found inside one. Negations, questions and narration ask for nothing.
/// - What follows "听写" or "给小林发微信" is text. It is never read again as
///   a command, a number or a confirmation.
/// - While dictating, whatever is not a whole command is dictated as said.
/// - Requests 一起做 already understands go back to it as said. Anything else
///   is refused in plain words, never guessed.
/// - The network is not switched here. "断开网络" is refused, and "打开 Wi-Fi"
///   never becomes an app called Wi-Fi.
/// - `.message` is a draft on this Mac. Nothing here sends.
public enum DeskMedia: String, Equatable, Sendable { case play, pause, next, previous }

/// Which card a spoken confirmation is for. The app checks it against the card on screen.
/// `.send` only answers a message draft's card: nothing here, and nothing it returns, sends.
public enum DeskConfirmation: Equatable, Sendable { case generic, send }

public enum DeskIntent: Equatable, Sendable {
    case open(String), scroll(up: Bool), appearance, summarize, media(DeskMedia), volume(Int)
    case dictation(Bool), dictate(String), compose(to: String), message(to: String, text: String)
    case together(String), confirm(DeskConfirmation), cancel, end, help, reject(String)
}

public struct DeskContext: Equatable, Sendable {
    public var dictating: Bool
    /// A music player is the app in front.
    public var player: Bool
    /// A Together task is running or waiting.
    public var taskActive: Bool

    public init(dictating: Bool = false, player: Bool = false, taskActive: Bool = false) {
        self.dictating = dictating
        self.player = player
        self.taskActive = taskActive
    }
}

public struct DeskDialog: Equatable, Sendable {
    /// Who the next sentence is for: set by "给小林发微信", cleared by its words, "取消" or `reset`.
    public private(set) var pendingRecipient: String?
    static let maxMessageLength = 200

    public init() {}

    public mutating func reset() { pendingRecipient = nil }

    public mutating func accept(_ text: String, context: DeskContext) -> DeskIntent {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return .reject(Desk.unheard) }
        let line = Desk.Line(said, narrating: context.dictating)
        // The words that stop or approve mean the same everywhere and are never a message.
        if let word = Desk.control(line) {
            if word == .cancel || word == .end { pendingRecipient = nil }
            return word
        }
        if let to = pendingRecipient { return words(line, to: to) }
        let intent = Desk.read(line, context)
        if case .compose(let to) = intent { pendingRecipient = to }
        guard context.dictating else { return intent }
        switch intent {
        case .reject: return .dictate(said)
        // Only the words that halt a running task leave the dictation.
        case .together: return context.taskActive && Desk.halts(said) ? intent : .dictate(said)
        default: return intent
        }
    }

    /// The sentence after "给小林发微信" is what to tell 小林, whatever it says.
    private mutating func words(_ line: Desk.Line, to: String) -> DeskIntent {
        if Desk.repicks.contains(line.key) {
            pendingRecipient = nil
            return .cancel
        }
        // "给小周发微信" alone picks again. With words after it, it is the message.
        if case .to(let other)? = Desk.note(line.body, loose: false) {
            pendingRecipient = other
            return .compose(to: other)
        }
        let text = Desk.spoken(line.said)
        guard text.contains(where: { !$0.isPunctuation && !$0.isWhitespace }) else { return .reject(Desk.wordless(to)) }
        guard text.count <= Self.maxMessageLength else { return .reject(Desk.tooLong) }
        pendingRecipient = nil
        return .message(to: to, text: text)
    }
}

private enum Desk {
    static let unheard = "没有听清，请再说一次。"
    static let asked = "这句听起来不是在让我做事，所以没有执行。要操作请直接说，比如“打开浏览器”。"
    static let declined = "好的，不做。需要的时候直接说要做的事就行。"
    static let confirmAlone = "确认要单独说，比如“确认”或“确认发送”。这次没有执行。"
    static let volumeRange = "音量请说 0 到 100 之间的一个数，比如“把音量调到百分之三十”。"
    static let toggleOnly = "现在只能在深色和浅色之间来回切换，请说“切换外观”。"
    static let offline = "开关 Wi-Fi 和网络我做不了，这次没有执行。需要的话请在菜单栏或系统设置里手动操作。"
    static let appName = "“打开”后面请只说一个应用名，比如“打开备忘录”。"
    static let whom = "要发给谁？请说“给小林发微信”。"
    static let whichOne = "没听出要发给谁，请说出对方的名字，比如“给小林发微信”。"
    static let oneOnly = "一次只能发给一个人，不支持群发。请只说一位联系人。"
    static let unparted = "没分清收件人和内容。请先说“给小林发微信”，再说要发的话。"
    static let tooLong = "内容超过 \(DeskDialog.maxMessageLength) 个字了。请说短一点，或者在草稿里手动输入。"

    static func wordless(_ to: String) -> String { "要对\(Together.short(to))说什么？直接说内容，或者说“取消”。" }

    static func unknown(_ said: String) -> String {
        "没听懂“\(Together.short(said))”。可以说“打开备忘录”“往下”“把音量调到百分之三十”，或者问“你能做什么”。"
    }

    static let softEdge = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。，、！；：.,!;:~～…"))
    static let edge = softEdge.union(CharacterSet(charactersIn: "?？"))
    static let marks: Set<Character> = ["，", ",", "：", ":"]
    static let quotes: [Character: Character] = ["「": "」", "『": "』", "“": "”", "\"": "\"", "'": "'", "‘": "’"]
    static let polite = ["麻烦你", "麻烦", "劳驾", "请你", "请", "你帮我", "帮我", "帮忙", "好的", "那就", "嗯", "呃"]
    /// Said after a request and not part of it.
    static let chimes = ["谢谢你", "谢谢", "吧", "啊", "呀", "哈", "啦", "呗", "哦"]
    static let asking = ["要不要", "能不能", "可不可以", "是不是", "会不会", "该不该", "有没有", "是否", "为什么", "为啥", "怎么", "什么时候"]
    static let wondering = ["什么", "怎么", "为啥", "哪个", "哪里", "哪些", "多少", "是不是", "能不能", "要不要", "有没有", "可不可以"]
    static let negations = ["不要", "别", "不想", "不用", "不必", "不准", "不许", "不能", "不可以", "我不", "先不", "先别", "千万别", "千万不要"]
    static let pointers = ["它", "他", "她", "这", "那", "这个", "那个"]
    static let maxName = 12

    /// One sentence in the forms the tables are matched against.
    struct Line {
        /// As said, without the spaces around it.
        let said: String
        /// Without "请" and "帮我" before it. Still the speaker's own characters.
        let body: String
        /// Without "给我" and what is said after a request; case and inner spaces kept.
        let shown: String
        /// `shown` in lower case without spaces: what the fixed phrases are compared to.
        let key: String
        /// `key` without "一下".
        let plain: String
        let asks: Bool

        init(_ said: String, narrating: Bool) {
            self.said = said
            body = Desk.unprefixed(said, Desk.polite)
            // "我想听歌" asks for music. Inside a dictation it is a sentence about wanting.
            let request = Desk.unprefixed(body, (narrating ? ["给我"] : ["给我", "我想要", "我想", "我要"]) + Desk.polite)
            shown = Desk.tidy(request)
            key = Desk.squeeze(shown)
            plain = key.replacingOccurrences(of: "一下", with: "")
            let open = request.trimmingCharacters(in: Desk.softEdge)
            let folded = key
            // "打开浏览器是什么意思" asks about the words. It does not say them.
            asks = open.hasSuffix("?") || open.hasSuffix("？") || folded.hasSuffix("吗") || Desk.asking.contains { folded.hasPrefix($0) }
                || Desk.wondering.contains { folded.contains($0) }
        }
    }

    static func unprefixed(_ text: String, _ words: [String]) -> String {
        var rest = Substring(text)
        for _ in 0..<4 {
            guard let word = words.first(where: { rest.hasPrefix($0) }) else { break }
            rest = rest.dropFirst(word.count).drop { $0.isWhitespace || "，,、".contains($0) }
        }
        return String(rest)
    }

    /// Full-width forms folded, no punctuation around it, no "吧" or "谢谢" after it.
    static func tidy(_ text: String) -> String {
        var out = text.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: edge)
        // "打开贴吧" names an app.
        while !out.hasSuffix("贴吧"), let tail = chimes.first(where: { out.hasSuffix($0) && out.count > $0.count }) {
            out = String(out.dropLast(tail.count)).trimmingCharacters(in: edge)
        }
        return out
    }

    static func digit(_ c: Character) -> Bool { c.isASCII && c.isWholeNumber }

    /// Lower case without spaces; "Wi-Fi", "wi fi" and "WIFI" are one word.
    static func squeeze(_ text: String) -> String {
        let c = Array(text.lowercased())
        var out = ""
        for (i, ch) in c.enumerated() {
            guard ch.isWhitespace else {
                out.append(ch)
                continue
            }
            // "30 50" stays two numbers and never becomes 3050.
            if let last = out.last, digit(last), let next = c[(i + 1)...].first(where: { !$0.isWhitespace }), digit(next) { out.append(" ") }
        }
        return out.replacingOccurrences(of: "wi-fi", with: "wifi")
    }

    static func unquoted(_ text: String) -> String {
        guard text.count >= 2, let first = text.first, let closer = quotes[first], text.last == closer else { return text }
        return String(text.dropFirst().dropLast())
    }

    // MARK: Words that stop or approve

    static let cancels: Set<String> = ["取消", "取消一下", "取消操作", "取消发送", "算了", "不用了", "不要了", "不发了", "不要发", "不要发了",
                                       "不要发送", "别发", "别发了", "别发送", "不发送", "先不发", "先别发"]

    static let ends: Set<String> = {
        var out: Set<String> = ["别听了", "不用听了", "关闭麦克风"]
        // 聆听 is rare enough that the recogniser also writes 零听 or 灵听.
        for verb in ["结束", "停止", "退出", "关闭"] {
            for noun in ["聆听", "收听", "监听", "零听", "灵听", "领听"] { out.insert(verb + noun) }
        }
        return out
    }()

    static let confirms: [String: DeskConfirmation] = {
        var out: [String: DeskConfirmation] = [:]
        for yes in ["确认", "确定"] {
            out[yes] = .generic
            for word in ["发送", "发出"] { out[yes + word] = .send }
        }
        return out
    }()

    /// While a message waits for its words: choose somebody else.
    static let repicks: Set<String> = ["换个人", "换一个人", "换人", "重新选人", "重新选", "重选", "选错了", "选错人了", "发错人了", "人不对",
                                       "不是他", "不是她"]

    /// "确认发送吗" and "确认发送然后…" are not in the tables, so they confirm nothing.
    static func control(_ line: Line) -> DeskIntent? {
        guard !line.asks else { return nil }
        if cancels.contains(line.key) { return .cancel }
        if ends.contains(line.key) { return .end }
        return confirms[line.key].map { DeskIntent.confirm($0) }
    }

    // MARK: One sentence

    static let dictation: [String: Bool] = {
        var out: [String: Bool] = ["听写模式": true, "听写结束": false, "听写完毕": false, "听写完了": false, "不听写了": false]
        for verb in ["开始", "开启", "打开", "进入", "启动"] {
            out[verb + "听写"] = true
            out[verb + "听写模式"] = true
        }
        for verb in ["停止", "结束", "关闭", "退出"] {
            out[verb + "听写"] = false
            out[verb + "听写模式"] = false
        }
        return out
    }()

    static func read(_ line: Line, _ context: DeskContext) -> DeskIntent {
        if TogetherGuide.isQuestion(line.said) { return .help }
        if !line.asks, let on = dictation[line.plain] { return .dictation(on) }
        if let text = literal(line.body, dictating: context.dictating) { return .dictate(text) }
        switch note(line.body, loose: !context.dictating) {
        case .to(let name)?: return .compose(to: name)
        case .words(let name, let text)?: return .message(to: name, text: text)
        case .stop(let why)?: return .reject(why)
        case nil: break
        }
        if !line.asks, let intent = command(line, context) { return intent }
        return unclaimed(line)
    }

    /// "听写 断开网络": what follows is text. While dictating, "听写" may itself be dictated,
    /// so only a pause or a colon after it sets the text apart.
    static func literal(_ body: String, dictating: Bool) -> String? {
        guard body.hasPrefix("听写") else { return nil }
        let rest = body.dropFirst(2)
        guard let next = rest.first else { return nil }
        if dictating, !next.isWhitespace, !marks.contains(next) { return nil }
        let text = unquoted(rest.drop { $0.isWhitespace || marks.contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines))
        return text.isEmpty ? nil : text
    }

    /// What no table claims: Together's if it understands every word of it, otherwise refused.
    static func unclaimed(_ line: Line) -> DeskIntent {
        let steps = plan(line.said)
        if line.asks {
            // "输入 你明天来吗" types a question and "查找 什么是合同" looks for one. Neither asks.
            if let last = steps?.last, takesText(last) { return .together(line.said) }
            return .reject(asked)
        }
        if ["确认", "确定"].contains(where: { line.key.hasPrefix($0) }) { return .reject(confirmAlone) }
        if negations.contains(where: { line.key.hasPrefix($0) }) {
            // "别动" and "不要点" stop things. "先别打开浏览器" must not open it.
            if let steps, steps.count == 1, !isStep(steps[0]) { return .together(line.said) }
            return .reject(declined)
        }
        guard let steps else { return .reject(switchesLink(line.key) ? offline : unknown(line.said)) }
        // "切到 Wi-Fi" would look for an app of that name.
        if steps.count == 1, case .step(.switchApp(let name)) = steps[0], link(name) { return .reject(offline) }
        return .together(line.said)
    }

    /// A step whose words are text to find, click or type, whatever they say.
    static func takesText(_ phrase: TogetherPhrase) -> Bool {
        switch phrase {
        case .step(.type), .step(.find), .step(.click): return true
        default: return false
        }
    }

    static func isStep(_ phrase: TogetherPhrase) -> Bool {
        if case .step = phrase { return true }
        return false
    }

    /// The phrases Together reads in `said`, or nil when it would guess: a word it does not
    /// know, words it drops before its first verb ("别打开浏览器"), or a confirmation in passing.
    static func plan(_ said: String) -> [TogetherPhrase]? {
        var text = said
        if let first = TogetherParser.goesFirst(said), first.explicit { text = String(said.dropFirst(first.length)) }
        let clauses = TogetherParser.parse(text, voice: true)
        let lead = text.prefix { $0.isWhitespace || TogetherParser.separators.contains($0) }.count
        guard let head = clauses.first, head.start == lead else { return nil }
        let steps = clauses.map(\.phrase)
        for step in steps {
            if case .unknown = step { return nil }
            if step == .approve { return nil }
        }
        return steps
    }

    static func halts(_ said: String) -> Bool {
        guard let steps = plan(said), !steps.isEmpty else { return false }
        return steps.allSatisfy { $0 == .pause || $0 == .stop }
    }

    // MARK: Messages

    enum Note: Equatable {
        case to(String)
        case words(to: String, text: String)
        case stop(String)
    }

    /// Where "发个微信" ends when it begins at `at`.
    static func sent(_ c: [Character], _ at: Int) -> Int? {
        guard at < c.count, c[at] == "发" || c[at] == "回" else { return nil }
        var i = at + 1
        if let measure = ["一条", "一个", "条", "个"].first(where: { c[i...].starts(with: $0) }) { i += measure.count }
        guard let via = ["微信消息", "微信", "消息", "信息"].first(where: { c[i...].starts(with: $0) }) else { return nil }
        return i + via.count
    }

    /// "说明一下情况" explains; "说明天见" says 明天见.
    static func explains(_ c: ArraySlice<Character>, _ at: Int) -> Bool {
        guard at + 1 < c.endIndex, c[at + 1] == "明" else { return false }
        return !(at + 2 < c.endIndex && "天早晚年后儿".contains(c[at + 2]))
    }

    /// "给小林发微信", with or without the words to send. nil when the sentence is not one.
    /// `loose` lets the words follow with no pause ("给小林发微信明天见"); a dictation does not.
    static func note(_ body: String, loose: Bool) -> Note? {
        let c = Array(body)
        var who = c[0..<0]
        var rest = c[0..<0]
        if let first = c.first, "给跟向".contains(first) {
            // "给…发微信" closes the name by itself.
            guard let at = (1..<min(c.count, maxName + 2)).first(where: { sent(c, $0) != nil }), let end = sent(c, at) else { return nil }
            who = c[1..<at]
            rest = c[end...]
        } else if var i = sent(c, 0) {
            while i < c.count, c[i].isWhitespace { i += 1 }
            guard i < c.count, c[i] == "给" else { return .stop(whom) }
            var from = i + 1
            while from < c.count, c[from].isWhitespace { from += 1 }
            // "发微信给小林说…": only a pause or "说" ends the name.
            let end = (from..<c.count).first { c[$0].isWhitespace || marks.contains(c[$0]) || ($0 > from && c[$0] == "说") } ?? c.count
            who = c[from..<end]
            rest = c[end...]
            if end == c.count, who.count > 4, who.allSatisfy({ !$0.isASCII }) { return .stop(unparted) }
        } else {
            return nil
        }
        let (name, problem) = person(String(who))
        if let problem { return .stop(problem) }
        var i = rest.startIndex
        var apart = false
        var led = false
        func skip() {
            while i < rest.endIndex, rest[i].isWhitespace || marks.contains(rest[i]) {
                i += 1
                apart = true
            }
        }
        skip()
        let leads = ["告诉他们", "告诉他", "告诉她", "跟他说", "跟她说", "对他说", "对她说", "内容是", "内容为", "就说", "说"]
        if let lead = leads.first(where: { rest[i...].starts(with: $0) }), !(lead == "说" && explains(rest, i)) {
            i += lead.count
            led = true
            apart = true
            skip()
        }
        let text = unquoted(String(rest[i...]).trimmingCharacters(in: .whitespacesAndNewlines))
        let tail = squeeze(tidy(text))
        if tail.isEmpty || (!led && (chimes.contains(tail) || tail == "一下")) { return .to(name) }
        // "给小林发微信吗", "给小林发微信了": asked or told, not requested.
        if !led, ["吗", "嘛", "了", "了吗", "好吗", "可以吗", "行吗", "好不好", "行不行", "了没", "了没有", "没有", "没"].contains(tail) {
            return .stop(asked)
        }
        if !apart {
            guard loose else { return nil }
            // "给小林发微信的时候…" talks about messaging.
            if ["的", "了", "时", "之前", "之后", "以后", "后", "前", "过"].contains(where: { text.hasPrefix($0) }) { return .stop(unparted) }
        }
        guard text.count <= DeskDialog.maxMessageLength else { return .stop(tooLong) }
        return .words(to: name, text: text)
    }

    static func several(_ name: String, _ joiners: String) -> Bool {
        let c = Array(name)
        if c.count > 2, c[1..<(c.count - 1)].contains(where: { joiners.contains($0) }) { return true }
        return name.contains("以及") || name.contains("还有")
    }

    /// One named person, or why not: nobody, "他", everybody, or two people.
    static func person(_ raw: String) -> (name: String, problem: String?) {
        let name = unquoted(raw.trimmingCharacters(in: edge))
        let key = squeeze(name)
        if key.isEmpty { return (name, whom) }
        if ["他", "她", "它", "你", "我", "自己", "我自己", "谁", "某人", "别人", "对方", "那个人", "这个人"].contains(key) { return (name, whichOne) }
        let crowd = ["大家", "各位", "全体", "全员", "通讯录", "朋友圈"].contains(key)
            || ["所有", "全部", "每个", "每位", "全体", "一群"].contains(where: { key.hasPrefix($0) })
            || ["们", "群", "群里", "群聊", "等人"].contains(where: { key.hasSuffix($0) })
        let spaced = name.contains(where: { $0.isWhitespace }) && name.contains(where: { !$0.isASCII })
        if crowd || spaced || several(name, "和跟与及、，,&+") { return (name, oneOnly) }
        if name.count > maxName || name.contains(where: { "。！？!?；;：:".contains($0) }) { return (name, unparted) }
        return (name, nil)
    }

    /// The words of a message as said. "内容是 …" only introduces them.
    static func spoken(_ said: String) -> String {
        var rest = Substring(said)
        if let lead = ["内容是", "内容为", "正文是", "就说"].first(where: { rest.hasPrefix($0) }) {
            rest = rest.dropFirst(lead.count).drop { $0.isWhitespace || marks.contains($0) }
        }
        return unquoted(rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Whole-sentence commands

    /// "打开 Wi-Fi" names the connection, not an app, and the connection is not switched here.
    static func link(_ name: String) -> Bool {
        let key = squeeze(name)
        return key.contains("wifi") || key.contains("wlan") || ["网络", "网", "无线", "无线网", "无线网络", "无线局域网", "网络连接"].contains(key)
    }

    /// A short sentence about switching the network, said in words nothing else claims: "断网", "把网络关掉".
    static func switchesLink(_ key: String) -> Bool {
        guard key.count <= 10, ["wifi", "wlan", "无线网", "无线局域网", "网络", "断网", "联网", "连网"].contains(where: { key.contains($0) }) else {
            return false
        }
        return key.contains(where: { "断关开连停启切".contains($0) })
    }

    static let media: [String: DeskMedia] = {
        var out: [String: DeskMedia] = [:]
        for word in ["播放", "播放音乐", "播放歌曲", "放音乐", "放歌", "放首歌", "听音乐", "听歌", "开始播放", "继续播放", "继续播放音乐", "继续放",
                     "继续放歌", "继续听歌", "恢复播放", "接着播放", "接着放", "音乐继续"] { out[word] = .play }
        for word in ["暂停音乐", "暂停播放", "暂停歌曲", "暂停这首歌", "音乐暂停", "把音乐暂停", "停止播放", "停止音乐", "别放了", "别播了",
                     "不要放了"] { out[word] = .pause }
        // The recogniser also writes 首 as 手.
        for song in ["首", "首歌", "曲", "手"] {
            for lead in ["", "播放", "放", "切到", "跳到", "换到"] {
                out[lead + "下一" + song] = .next
                out[lead + "上一" + song] = .previous
            }
        }
        for word in ["下首", "下首歌", "切歌", "换一首", "换首歌", "换歌"] { out[word] = .next }
        for word in ["上首", "上首歌", "回到上一首", "返回上一首"] { out[word] = .previous }
        return out
    }()

    static let scrolls: [String: Bool] = {
        var out: [String: Bool] = [:]
        for (way, up) in [("下", false), ("上", true)] {
            for lead in ["往", "向", "朝"] {
                for move in ["", "滚动", "滚", "滑动", "滑", "翻页", "翻", "拉", "走", "看"] { out[lead + way + move] = up }
            }
            for word in [way + "滚", way + "滑", way + "翻", way + "拉", way + "翻页", way + "一页", "翻到" + way + "一页"] { out[word] = up }
        }
        return out
    }()

    /// "往下", "再往下一点", "下翻一页". true is up.
    static func scroll(_ key: String) -> Bool? {
        var rest = Substring(key)
        if let lead = ["继续", "再", "页面", "网页"].first(where: { rest.hasPrefix($0) && rest.count > $0.count }) { rest = rest.dropFirst(lead.count) }
        while true {
            if let up = scrolls[String(rest)] { return up }
            guard let tail = ["一点点", "一点", "一些", "一页", "一屏", "点"].first(where: { rest.hasSuffix($0) && rest.count > $0.count }) else {
                return nil
            }
            rest = rest.dropLast(tail.count)
        }
    }

    static let appearance: Set<String> = {
        var out: Set<String> = ["外观切换", "深浅模式切换", "深浅色切换"]
        for verb in ["切换", "切", "换", "换个", "更换", "改变"] {
            for look in ["外观", "外观模式", "深浅模式", "深浅色模式", "深浅色", "深浅外观", "明暗模式", "显示模式", "主题", "深色模式", "浅色模式",
                         "暗色模式", "夜间模式", "深色浅色"] { out.insert(verb + look) }
        }
        return out
    }()

    /// "切换到深色模式" names one look. `.appearance` can only swap them.
    static let shades = ["深色", "浅色", "暗色", "夜间模式", "暗黑", "黑暗模式"]

    static let pages = ["当前页面", "当前网页", "当前文章", "当前页", "这个页面", "这个网页", "这篇文章", "这篇", "这一页", "这页", "本页", "页面", "网页",
                        "全文"]

    /// "概括当前页面", "把这个网页总结一下". A lone "总结" only counts when `bare`.
    static func summarizes(_ key: String, bare: Bool) -> Bool {
        var rest = Substring(key)
        let fronted = rest.hasPrefix("把")
        if fronted { rest = rest.dropFirst() }
        let verbs = ["概括", "总结", "归纳", "提炼", "概述", "摘要"]
        guard let verb = verbs.first(where: { fronted ? rest.hasSuffix($0) : rest.hasPrefix($0) }) else { return false }
        rest = fronted ? rest.dropLast(verb.count) : rest.dropFirst(verb.count)
        if rest.isEmpty { return bare && !fronted }
        guard let page = pages.first(where: { rest.hasPrefix($0) }) else { return false }
        return ["", "内容", "的内容", "要点", "的要点", "重点", "的重点"].contains(String(rest.dropFirst(page.count)))
    }

    static let levels = ["调整到", "调整为", "调整成", "调节到", "设置到", "设置为", "设置成", "调到", "调成", "调为", "调至", "设为", "设成", "设到",
                         "开到", "改成", "改为", "改到", "降到", "升到", "加到", "减到", "调", "到", "为", "是"]
    static let numerals: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8,
                                             "九": 9]

    /// 0 to 100 as "30", "三十", "十五" or "一百". No sign, fraction, range, "多" or "左右".
    static func number(_ text: String) -> Int? {
        let c = Array(text)
        if !c.isEmpty, c.allSatisfy({ digit($0) }) { return c.count <= 3 && (c.count == 1 || c[0] != "0") ? Int(text) : nil }
        if text == "一百" { return 100 }
        if text == "十" { return 10 }
        let ones = c.map { numerals[$0] }
        switch c.count {
        case 1: return ones[0]
        case 2 where c[0] == "十": return ones[1].flatMap { $0 > 0 ? 10 + $0 : nil }
        case 2 where c[1] == "十": return ones[0].flatMap { $0 > 0 ? $0 * 10 : nil }
        case 3 where c[1] == "十":
            guard let tens = ones[0], let unit = ones[2], tens > 0, unit > 0 else { return nil }
            return tens * 10 + unit
        default: return nil
        }
    }

    /// "百分之三十", "30%", "30". "100分" is not a percentage.
    static func percent(_ text: Substring) -> Int? {
        var rest = text
        let spoken = rest.hasPrefix("百分之")
        if spoken { rest = rest.dropFirst(3) }
        if rest.hasSuffix("%") {
            if spoken { return nil }
            rest = rest.dropLast()
        }
        if spoken, rest == "百" { return 100 }
        guard let value = number(String(rest)), value <= 100 else { return nil }
        return value
    }

    /// "把音量调到百分之三十". Once a sentence is about the volume it is one whole number
    /// from 0 to 100 or it is refused: a wrong guess here is loud.
    static func volume(_ key: String) -> DeskIntent? {
        if ["静音", "系统静音", "电脑静音"].contains(key) { return .volume(0) }
        var rest = Substring(key)
        if let lead = ["把", "将"].first(where: { rest.hasPrefix($0) }) { rest = rest.dropFirst(lead.count) }
        if let owner = ["系统的", "系统", "电脑的", "电脑"].first(where: { rest.hasPrefix($0) }) { rest = rest.dropFirst(owner.count) }
        guard let noun = ["音量", "声音"].first(where: { rest.hasPrefix($0) }) else { return nil }
        rest = rest.dropFirst(noun.count)
        let verb = levels.first(where: { rest.hasPrefix($0) })
        // "声音很好听" is about a sound, not the volume.
        if noun == "声音", verb == nil { return nil }
        if let verb { rest = rest.dropFirst(verb.count) }
        guard let level = percent(rest) else { return .reject(volumeRange) }
        return .volume(level)
    }

    /// What the recogniser hears for an app, and the short names people use.
    static let aliases = ["网易云": "网易云音乐", "网抑云": "网易云音乐", "网易音乐": "网易云音乐", "游览器": "浏览器", "流览器": "浏览器",
                          "威信": "微信", "维信": "微信"]

    /// "打开备忘录" names one app. A tab ("打开浏览器的项目看板网页") or several steps are
    /// Together's, which `unclaimed` decides.
    static func open(_ line: Line) -> DeskIntent? {
        guard let verb = ["打开", "启动"].first(where: { line.shown.hasPrefix($0) }) else { return nil }
        var rest = Substring(line.shown).dropFirst(verb.count).drop { $0.isWhitespace }
        if rest.hasPrefix("一下") { rest = rest.dropFirst(2) }
        if rest.hasSuffix("一下") { rest = rest.dropLast(2) }
        var name = unquoted(rest.trimmingCharacters(in: edge))
        if let kind = ["这个应用", "应用程序", "应用", "软件", "程序"].first(where: { name.hasSuffix($0) && name.count > $0.count }) {
            name = String(name.dropLast(kind.count)).trimmingCharacters(in: edge)
        }
        let steps = TogetherParser.parse("打开" + name, voice: true).map(\.phrase)
        guard steps.count == 1, case .step(.switchApp) = steps[0] else { return name.isEmpty ? .reject(appName) : nil }
        if link(name) { return .reject(offline) }
        let key = squeeze(name)
        // "打开浏览器了" tells; "打开浏览器然后往下" and "打开浏览器和微信" are more than one app.
        let more = ["然后", "接着", "之后", "随后", "并且", "同时", "再"].contains(where: { name.contains($0) }) || several(name, "和跟与、，,")
        if pointers.contains(key) || name.hasSuffix("了") || name.contains("的") || name.count > 16 || more { return .reject(appName) }
        return .open(aliases[key] ?? name)
    }

    static func command(_ line: Line, _ context: DeskContext) -> DeskIntent? {
        let key = line.plain
        if let action = media[key] { return .media(action) }
        // A lone "暂停" is the player's only when nothing else could be meant.
        if key == "暂停" { return context.player && !context.taskActive ? .media(.pause) : nil }
        if let up = scroll(key) { return .scroll(up: up) }
        if appearance.contains(key) { return .appearance }
        if key.count <= 12, shades.contains(where: { key.contains($0) }) { return .reject(toggleOnly) }
        if summarizes(key, bare: !context.dictating) { return .summarize }
        return volume(key) ?? open(line)
    }
}
