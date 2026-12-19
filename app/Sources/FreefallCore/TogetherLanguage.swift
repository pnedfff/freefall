import Foundation

/// 「一起做」: one continuing session across apps, driven by Mandarin speech
/// or typing. This file is the language half: what a sentence asks for, which
/// running app a spoken name means, what must stay manual, and which part of
/// a growing transcript is new. `TogetherSession` decides what happens.
public enum Together {
    public static let title = "一起做"
    /// A clause that has not changed for this long may start what can be taken back.
    public static let settleSeconds: Double = 0.45
    /// Speech that has not changed for this long is a whole request.
    public static let quietSeconds: Double = 1.1
    /// The microphone closes after this long without a new word.
    public static let micIdleSeconds: Double = 90
    /// An operate session nobody uses goes back to preview.
    public static let operateIdleSeconds: Double = 300
    /// An unanswered confirmation means no.
    public static let confirmSeconds: Double = 15
    /// Past this many characters a quiet moment starts a new recognition.
    public static let restartLength = 60
    /// Recognitions in a row that heard nothing before the microphone closes.
    public static let maxEmptyRuns = 6
    public static let maxItems = 40
    public static let maxTyped = 500
    public static let welcome = "试试“切到日历，查找今天”。"
    public static let examples = ["切到 备忘录，查找 项目", "不是项目，改成计划", "点它", "等一下", "继续"]

    public static func short(_ text: String, _ limit: Int = 18) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}

/// One thing to do in an app.
public enum TogetherStep: Equatable, Sendable {
    case switchApp(String)
    case browserTab(String)
    case find(String)
    case click(String)
    /// "点它": the thing found last.
    case clickIt
    case scroll(up: Bool)
    case type(String)
    /// Read the selected text of the app in front (never the clipboard).
    case grab
    /// Type what `grab` read.
    case typeCarried

    /// The spoken target that "不是 X，改成 Y" may replace.
    public var argument: String? {
        switch self {
        case .switchApp(let text), .browserTab(let text), .find(let text), .click(let text), .type(let text): return text
        default: return nil
        }
    }

    func replacing(_ new: String) -> TogetherStep {
        switch self {
        case .switchApp: return .switchApp(new)
        case .browserTab: return .browserTab(new)
        case .find: return .find(new)
        case .click: return .click(new)
        case .type: return .type(new)
        default: return self
        }
    }

    public var isSwitch: Bool {
        if case .switchApp = self { return true }
        return false
    }

    public var words: String {
        switch self {
        case .switchApp(let name): return "切到「\(Together.short(name))」"
        case .browserTab(let text): return "切到标签「\(Together.short(text))」"
        case .find(let text): return "查找「\(Together.short(text))」"
        case .click(let text): return "点击「\(Together.short(text))」"
        case .clickIt: return "点它"
        case .scroll(let up): return up ? "向上滚动" : "向下滚动"
        case .type(let text): return "输入“\(Together.short(text))”"
        case .grab: return "读取选中的文字"
        case .typeCarried: return "输入选中的文字"
        }
    }
}

public enum TogetherPhrase: Equatable, Sendable {
    case step(TogetherStep)
    case pause, cancel, resume, stop, end, approve
    /// "不是…", "不对": something is wrong, the replacement has not been said.
    case objection
    case correct(from: String?, to: String)
    case unknown(String)
}

public struct TogetherClause: Equatable, Sendable {
    public var phrase: TogetherPhrase
    /// Where the clause begins, in characters of the parsed text.
    public var start: Int
    /// What an objection without a replacement says is wrong: "不是今天" names 今天.
    var disputed: String?

    public init(phrase: TogetherPhrase, start: Int) {
        self.phrase = phrase
        self.start = start
    }
}

/// Splits a sentence into clauses at its verbs. Speech arrives without
/// punctuation ("切到备忘录查找项目再切到日历"), so a new verb closes the
/// clause before it; what follows "输入" is literal and only ends at an
/// explicit "然后". Typed text never loses words to a control word inside a
/// target ("点击 取消" clicks 取消). The words that put a request before the
/// task in hand ("插队", "先", "做完再回来") only count at the head of a
/// sentence or where a clause ends, never inside what is typed or quoted.
public enum TogetherParser {
    enum Kind {
        case switchApp, find, click, type, scrollUp, scrollDown, carry
        case pause, cancel, resume, stop, end, approve
        case objection, wrong, replace, unknown
        /// "做完再回来": neither a step nor a control word. It says the request goes first.
        case back
    }

    static let words: [(Kind, [String])] = [
        (.switchApp, ["切换到", "切换至", "切换回", "切回到", "切到", "切回", "切去", "回到", "前往", "跳到", "转到", "打开", "来到"]),
        (.find, ["查找一下", "查找", "找一下", "找到", "找找", "定位到", "定位", "找"]),
        (.click, ["点击一下", "点击", "点按", "点一下", "点开", "单击", "点选", "点"]),
        (.type, ["输入", "键入", "打字", "填入", "写入"]),
        (.scrollDown, ["向下滚动", "往下滚动", "向下滚", "往下滚", "向下滑动", "往下滑动", "向下滑", "往下滑", "向下翻", "往下翻", "往下拉", "下滑", "下翻"]),
        (.scrollUp, ["向上滚动", "往上滚动", "向上滚", "往上滚", "向上滑动", "往上滑动", "向上滑", "往上滑", "向上翻", "往上翻", "往上拉", "上滑", "上翻"]),
        (.carry, ["把选中的文字", "把选中的内容", "把选中的文本", "把选中文字", "把选中的", "把这段文字", "把这段话", "把这段"]),
        (.pause, ["等一下", "等一等", "等等", "等会儿", "等会", "稍等一下", "稍等", "暂停一下", "暂停", "停一下", "停一停", "停下来", "停下",
                  "先停", "别点", "不要点", "别动", "先别", "慢着", "停"]),
        (.cancel, ["取消", "算了", "不用了", "不要了"]),
        (.stop, ["全部停止", "停止"]),
        (.end, ["结束会话", "结束吧", "结束", "退出会话", "退出", "关闭会话", "不做了", "到此为止"]),
        (.resume, ["继续执行", "继续做", "继续吧", "继续", "接着做", "接着来", "恢复"]),
        (.approve, ["确认"]),
        // “不是 X” names the disputed target; “选错了” leaves the old target implicit.
        (.objection, ["不是"]),
        (.wrong, ["打开错了", "找错了", "点错了", "选错了", "切错了", "开错了", "搞错了", "弄错了", "说错了", "换一个", "不对", "错了"]),
        (.replace, ["改成", "换成", "改为", "换为", "应该是"]),
    ]

    /// Longest first, so "停止" is not read as "停".
    static let table: [(chars: [Character], kind: Kind)] = {
        var out: [(chars: [Character], kind: Kind)] = []
        for (kind, list) in words {
            for word in list { out.append((chars: Array(word), kind: kind)) }
        }
        return out.sorted { $0.chars.count > $1.chars.count }
    }()

    static let separators: Set<Character> = ["，", "。", "；", "！", "？", ",", ";", "!", "?", "、", "\n"]
    static let connectors: [[Character]] = ["然后", "接着", "之后", "随后", "最后", "并且", "还有", "同时", "再"].map { Array($0) }
    static let fillers: [[Character]] = ["麻烦你", "麻烦", "帮我", "给我", "我想", "我要", "那么", "那个", "就是", "请", "嗯", "呃", "那", "先"].map { Array($0) }
    static let particles: [[Character]] = ["一点点", "一点", "一下", "一些", "一页", "吧", "啊", "呀", "了", "哈", "哦"].map { Array($0) }
    static let pointers = ["这个按钮", "那个按钮", "刚才那个", "该按钮", "这一项", "这个", "那个", "这里", "那里", "它", "他", "她", "这", "那"]
    static let pointerChars: [[Character]] = pointers.map { Array($0) }
    static let quotes: [Character: Character] = ["「": "」", "『": "』", "“": "”", "\"": "\"", "'": "'", "‘": "’"]
    static let carryVerbs = ["粘贴", "复制", "输入", "填写", "填入", "填", "放", "带", "贴", "写", "拿", "搬"]
    static let here = ["这里", "这儿", "这", "这个", "当前", "当前应用", "当前窗口"]
    static let edge = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，。；！？,;!?、：:「」『』“”\"'‘’"))
    /// "已经打开的标签页": 打开 before one of these says what is there. It asks for nothing.
    static let opening: [Character] = Array("打开")
    static let described: [[Character]] = ["的", "着的", "了的", "过的"].map { Array($0) }
    static let opened = ["我已经打开的", "已经打开着的", "已经打开的", "已经开着的", "我打开的", "已打开的", "打开着的", "正开着的", "打开的", "开着的",
                         "已有的", "现有的"]
    static let another: [Character] = Array("换一个")
    /// Said on the way to a new target and never part of it: "嗯，我说的是明天吧".
    static let hums: [[Character]] = ["那个", "就是", "嗯", "呃", "额"].map { Array($0) }
    static let leadIns: [[Character]] = ["我想要的是", "我要找的是", "我说的是", "我指的是", "我要的是", "我想要的", "我要找的", "我是说", "我说的", "我指的",
                                         "我要的", "应该是", "应该", "是"].map { Array($0) }
    static let sighs: Set<Character> = ["吧", "啊", "呀", "哈", "呢", "了", "嘛", "哦"]
    /// Between the old target and "是": "不是今天，我说的是明天", "不是今天而是明天".
    static let speakers = ["我想要的", "我要找的", "我说的", "我指的", "我要的", "应该", "而"]
    static let pointing = ["这个", "那个", "这一", "那一", "刚才"]
    /// "插队 查找明天": said first, it puts the rest before the task in hand.
    static let queueJumps: [[Character]] = ["先做这一件事", "先做这件事", "先做这一件", "先做这件", "先做这个", "插一下队", "插个队", "插队"].map { Array($0) }
    /// The parts of "做完了再回来", "然后回到刚才的任务", "查完继续". Longest first where one begins another.
    static let finished: [[Character]] = ["处理完", "做完", "查完", "找完", "看完", "弄完", "搞完", "办完", "忙完", "点完", "写完", "填完", "用完", "搞定",
                                          "做好", "弄好", "查好", "找好", "完成", "完事", "完了", "好了", "结束"].map { Array($0) }
    static let joiners: [[Character]] = ["之后", "以后", "然后", "马上", "立刻", "记得", "了", "后", "再", "就", "要"].map { Array($0) }
    static let afterwards: [[Character]] = ["然后再", "之后再", "回头再", "待会再", "然后", "之后", "随后", "回头", "再"].map { Array($0) }
    static let returns: [[Character]] = ["切回来", "切回去", "回来", "回去", "返回"].map { Array($0) }
    static let returnsTo: [[Character]] = ["切换回", "切回到", "切回", "回到", "继续做", "继续", "接着做", "接着"].map { Array($0) }
    static let earlier: [[Character]] = ["上一个", "上一件", "刚才", "刚刚", "原来", "原先", "之前", "先前", "前面", "上个"].map { Array($0) }
    static let earlierTails: [[Character]] = ["的那个任务", "的那件事", "那个任务", "那件事", "的任务", "的事情", "的工作", "的操作", "的步骤", "的应用",
                                              "的窗口", "的事", "任务", "的"].map { Array($0) }
    static let goOn: [[Character]] = ["继续做", "继续", "接着做", "接着来", "接着"].map { Array($0) }

    static func has(_ chars: [Character], _ at: Int, _ word: [Character]) -> Bool {
        guard at >= 0, at + word.count <= chars.count else { return false }
        for k in 0..<word.count where chars[at + k] != word[k] { return false }
        return true
    }

    /// Length of the first word of `list` found at `at`.
    static func lead(_ chars: [Character], _ at: Int, _ list: [[Character]]) -> Int? {
        for word in list where has(chars, at, word) { return word.count }
        return nil
    }

    static func skipParticles(_ chars: [Character], _ from: Int) -> Int {
        var i = from
        while i < chars.count, let p = lead(chars, i, particles) { i += p }
        return i
    }

    static func control(_ kind: Kind) -> Bool {
        switch kind {
        case .pause, .cancel, .resume, .stop, .end, .approve: return true
        default: return false
        }
    }

    /// The words that stop things. They win whenever they are heard.
    static func interrupting(_ kind: Kind) -> Bool { kind == .pause || kind == .cancel || kind == .stop }

    static func takesArgument(_ kind: Kind) -> Bool {
        switch kind {
        case .switchApp, .find, .click, .type, .carry, .objection, .wrong, .replace, .unknown: return true
        default: return false
        }
    }

    /// "继续", "确认", "结束", a lone "停" and "换一个" only count as a whole clause:
    /// "退出登录" is not "退出", "停车场" is not "停", "切换一个标签" is not "换一个".
    static func usable(_ chars: [Character], _ at: Int, _ kind: Kind, _ len: Int) -> Bool {
        // "已经打开的标签页" is one target, not a second request to open something.
        if kind == .switchApp { return !(has(chars, at, opening) && lead(chars, at + len, described) != nil) }
        guard control(kind) || kind == .back || (kind == .wrong && has(chars, at, another)) else { return true }
        if interrupting(kind), len > 1 { return true }
        let after = skipParticles(chars, at + len)
        if after >= chars.count { return true }
        let c = chars[after]
        if c.isWhitespace || separators.contains(c) { return true }
        return lead(chars, after, connectors) != nil || keyword(chars, after) != nil
    }

    /// "做完再回来", "查完了就回去", "然后继续刚才的": afterwards, go back to what was set aside.
    /// The length of such words at `at`. "回来" needs a word before it and "继续" a finished one:
    /// alone they are a target ("点击 返回") or the control word.
    static func comesBack(_ chars: [Character], _ at: Int) -> Int? {
        var i = at
        var done = false
        var led = false
        if let n = lead(chars, i, finished) {
            i += n
            done = true
            led = true
            while let m = lead(chars, i, joiners) { i += m }
        } else if let n = lead(chars, i, afterwards) {
            i += n
            led = true
        }
        if let n = lead(chars, i, returnsTo), let m = lead(chars, i + n, earlier) {
            i += n + m
            if let tail = lead(chars, i, earlierTails) { i += tail }
            return i - at
        }
        if led, let n = lead(chars, i, returns) {
            i += n
            // "回来继续", "回去接着做刚才的".
            if let more = lead(chars, i, goOn) {
                i += more
                if let m = lead(chars, i, earlier) {
                    i += m
                    if let tail = lead(chars, i, earlierTails) { i += tail }
                }
            }
            return i - at
        }
        if done, let n = lead(chars, i, goOn) { return i + n - at }
        return nil
    }

    /// The words at the head of a sentence that put it before the task in hand. "插队" says so
    /// outright and is not part of the request: `length` characters go. "先" may only be the first
    /// of a list, and stays. Further in, after "输入" or in quotes, both are ordinary words.
    static func goesFirst(_ text: String) -> (explicit: Bool, length: Int)? {
        let chars = Array(text)
        let n = chars.count
        func gap(_ at: Int) -> Bool {
            chars[at].isWhitespace || separators.contains(chars[at]) || chars[at] == "：" || chars[at] == ":"
        }
        var i = 0
        var hops = 0
        while i < n {
            if gap(i) {
                i += 1
                continue
            }
            // "先停" and "先别" stop things. They put nothing first.
            if keyword(chars, i) != nil { return nil }
            if let jump = lead(chars, i, queueJumps) {
                i = skipParticles(chars, i + jump)
                while i < n, gap(i) { i += 1 }
                return (explicit: true, length: i)
            }
            if chars[i] == "先" { return (explicit: false, length: 0) }
            guard hops < 4, let skip = lead(chars, i, fillers) else { return nil }
            i += skip
            hops += 1
        }
        return nil
    }

    /// "先切到日历，再查找今天" is a list in its own order, not a request to go before another.
    static func listed(_ text: String, _ clauses: [TogetherClause]) -> Bool {
        let chars = Array(text)
        return clauses.dropFirst().contains { lead(chars, $0.start, connectors) != nil }
    }

    static func keyword(_ chars: [Character], _ at: Int) -> (kind: Kind, len: Int)? {
        // Before the verbs: "回到刚才的任务" is not an app called 刚才的任务.
        if let len = comesBack(chars, at), usable(chars, at, .back, len) { return (kind: .back, len: len) }
        for entry in table where has(chars, at, entry.chars) {
            if usable(chars, at, entry.kind, entry.chars.count) { return (kind: entry.kind, len: entry.chars.count) }
        }
        return nil
    }

    /// "它", "这个" and the like at `from`, with nothing else in the clause.
    static func pointsAt(_ chars: [Character], _ from: Int) -> Bool {
        var i = from
        while i < chars.count, chars[i].isWhitespace { i += 1 }
        for pointer in pointerChars where has(chars, i, pointer) {
            let after = skipParticles(chars, i + pointer.count)
            if after >= chars.count { return true }
            let c = chars[after]
            if c.isWhitespace || separators.contains(c) { return true }
            if lead(chars, after, connectors) != nil || keyword(chars, after) != nil { return true }
        }
        return false
    }

    /// Does a new clause start at `i`, inside the argument of the open clause?
    static func boundary(_ chars: [Character], _ i: Int, kind: Kind, start: Int, voice: Bool) -> Bool {
        guard i > 0, i > start || ((kind == .objection || kind == .wrong) && i == start) else { return false }
        let prev = chars[i - 1]
        let hard = separators.contains(prev)
        let soft = prev.isWhitespace
        // "查找明天，做完再回来", and "查找明天做完再回来" said aloud: the request ends where coming
        // back begins. After "输入" it is text, unless "然后" has said the text is over.
        if let len = comesBack(chars, i), usable(chars, i, .back, len) {
            if kind != .type { return hard || soft || voice }
            guard let c = lead(chars, i, connectors) else { return false }
            return c > 1 || hard || soft
        }
        var at = i
        var linked = false
        if let c = lead(chars, i, connectors) {
            // "再" alone is too common inside text to end what follows "输入".
            if kind != .type || c > 1 || hard || soft {
                at = i + c
                while at < chars.count, chars[at].isWhitespace { at += 1 }
                linked = true
            }
        }
        guard let hit = keyword(chars, at), hit.kind != .approve else { return false }
        if linked { return true }
        if control(hit.kind) {
            if hard { return kind != .type }
            // "不对继续": after an objection it is still the control word, not a new target.
            if kind == .wrong { return true }
            // Speech has no punctuation: "点击搜索等一下", "查找项目等一下切到日历". Not "查找暂停键".
            guard voice, hit.len > 1, interrupting(hit.kind) else { return false }
            let after = skipParticles(chars, at + hit.len)
            return after >= chars.count || lead(chars, after, connectors) != nil || keyword(chars, after) != nil
        }
        if kind == .type { return false }
        if hit.kind == .click, pointsAt(chars, at + hit.len) { return true }
        if hard { return true }
        if hit.len == 1 { return false }
        // "不对查找明天": after "不对" a verb is a new request, not the new target.
        if soft || kind == .switchApp || kind == .unknown || kind == .wrong { return true }
        switch hit.kind {
        case .switchApp, .scrollUp, .scrollDown, .carry, .replace, .objection, .wrong: return true
        default: return false
        }
    }

    public static func parse(_ text: String, voice: Bool) -> [TogetherClause] {
        scan(text, voice: voice).clauses
    }

    /// A verb at the very end that is still waiting for its words ("查找", then a breath).
    static func waits(_ kind: Kind) -> Bool {
        switch kind {
        case .switchApp, .find, .click, .type, .replace: return true
        default: return false
        }
    }

    /// The clauses of `text`, where a verb at its end begins when nothing follows it yet, and
    /// whether it says to come back afterwards ("做完再回来"), which is not a clause.
    static func scan(_ text: String, voice: Bool) -> (clauses: [TogetherClause], dangling: Int?, back: Bool) {
        let chars = Array(text)
        let n = chars.count
        var out: [TogetherClause] = []
        var current: (kind: Kind, start: Int, from: Int)?
        var dangling: Int?
        var back = false
        var i = 0

        func close(_ end: Int) {
            guard let o = current else { return }
            current = nil
            var stop = end
            // "输入 你好，然后…": the comma before "然后" is not part of the text.
            if o.kind == .type, end < n {
                while stop > o.start, chars[stop - 1].isWhitespace || separators.contains(chars[stop - 1]) { stop -= 1 }
            }
            let argument = o.start < stop ? String(chars[o.start..<stop]) : ""
            if end == n, waits(o.kind), tidy(argument).isEmpty { dangling = o.from }
            for phrase in phrases(o.kind, argument, voice: voice) { out.append(TogetherClause(phrase: phrase, start: o.from)) }
        }

        while i < n {
            guard let o = current else {
                if chars[i].isWhitespace || separators.contains(chars[i]) {
                    i += 1
                    continue
                }
                var j = i
                var hit = keyword(chars, j)
                var hops = 0
                while hit == nil, hops < 4, let skip = lead(chars, j, fillers) ?? lead(chars, j, connectors) {
                    j += skip
                    while j < n, chars[j].isWhitespace || separators.contains(chars[j]) { j += 1 }
                    hit = keyword(chars, j)
                    hops += 1
                }
                if let h = hit {
                    var k = j + h.len
                    if h.kind == .back {
                        back = true
                        k = skipParticles(chars, k)
                    } else if takesArgument(h.kind) {
                        while k < n, chars[k].isWhitespace { k += 1 }
                        current = (kind: h.kind, start: k, from: i)
                    } else {
                        k = skipParticles(chars, k)
                        out.append(TogetherClause(phrase: bare(h.kind), start: i))
                    }
                    i = k
                } else {
                    current = (kind: .unknown, start: i, from: i)
                    i += 1
                }
                continue
            }
            // Quoted text is taken as it is: 查找「你好，然后点击下一页」. A pair that opens and
            // closes differently is also safe further in: 切到浏览器里的「查找报告」标签页.
            if let closer = quotes[chars[i]], i == o.start || closer != chars[i], let end = chars[(i + 1)...].firstIndex(of: closer) {
                i = end + 1
                continue
            }
            if boundary(chars, i, kind: o.kind, start: o.start, voice: voice) {
                close(i)
                continue
            }
            i += 1
        }
        close(n)
        return (merged(out), dangling, back)
    }

    static func bare(_ kind: Kind) -> TogetherPhrase {
        switch kind {
        case .scrollUp: return .step(.scroll(up: true))
        case .scrollDown: return .step(.scroll(up: false))
        case .pause: return .pause
        case .cancel: return .cancel
        case .resume: return .resume
        case .stop: return .stop
        case .end: return .end
        case .approve: return .approve
        default: return .unknown("")
        }
    }

    static func tidy(_ raw: String) -> String { raw.trimmingCharacters(in: edge) }

    /// A screen or app name as it was meant: no quotes, no trailing "吧".
    static func target(_ raw: String, voice: Bool) -> String {
        var t = tidy(raw)
        if voice, t.count > 1, let last = t.last, "吧啊呀哈吗呢".contains(last) { t.removeLast() }
        return t
    }

    /// What follows "输入", kept as it is except for the wrapping quotes.
    static func literal(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = t.first, "：:，,".contains(first) { t.removeFirst() }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2, let first = t.first, let closer = quotes[first], t.last == closer { t = String(t.dropFirst().dropLast()) }
        return t
    }

    /// "这个" names nothing, and neither does "这个按钮".
    static func named(_ raw: String) -> String? {
        let t = tidy(raw)
        if t.isEmpty || pointers.contains(t) || t == "的" { return nil }
        return pointing.contains(where: { t.hasPrefix($0) }) ? nil : t
    }

    /// What "不是 X" says is wrong, without the words that lead on to the new target.
    static func old(_ raw: String) -> String? {
        var t = tidy(raw)
        if let tail = speakers.first(where: { t.hasSuffix($0) }) { t = String(t.dropLast(tail.count)) }
        return named(t)
    }

    /// The new target after an objection, without what only leads up to it:
    /// "嗯，我说的是明天" is 明天. Quoted text is taken as it is.
    static func replacement(_ raw: String, voice: Bool) -> String {
        let chars = Array(raw)
        let n = chars.count
        func gap(_ at: Int) -> Bool {
            at >= n || chars[at].isWhitespace || separators.contains(chars[at]) || chars[at] == "：" || chars[at] == ":"
        }
        var i = 0
        var led = false
        while i < n {
            if gap(i) {
                i += 1
            } else if quotes[chars[i]] != nil {
                break
            } else if let hum = lead(chars, i, hums) {
                i += hum
            } else if sighs.contains(chars[i]), gap(i + 1) || (!led && lead(chars, i + 1, leadIns) != nil) {
                i += 1
            } else if !led, let words = lead(chars, i, leadIns) {
                i += words
                led = true
            } else {
                break
            }
        }
        return target(String(chars[i...]), voice: voice)
    }

    /// “打开我的浏览器里的项目看板网页” means a tab, not an app
    /// called “我的浏览器里的项目看板网页”. Never invent a URL or type a search.
    static func tabRequest(_ raw: String) -> (browser: String, title: String)? {
        var s = raw.precomposedStringWithCompatibilityMapping
        let suffix = ["的标签页", "的网页", "的页面", "标签页", "网页", "页面", "标签"].first { s.hasSuffix($0) }
        if let suffix { s = tidy(String(s.dropLast(suffix.count))) }
        let names = ["Google Chrome", "GoogleChrome", "谷歌浏览器", "微软浏览器", "火狐浏览器", "浏览器", "Safari", "Chrome", "Firefox", "Edge", "Arc"]
        var browser = "浏览器"
        if let prefix = ["我的", "我"].first(where: { s.hasPrefix($0) }) {
            let rest = tidy(String(s.dropFirst(prefix.count)))
            if names.contains(where: { rest.lowercased().hasPrefix($0.lowercased()) }) { s = rest }
        }
        if let name = names.first(where: { s.lowercased().hasPrefix($0.lowercased()) }) {
            s = tidy(String(s.dropFirst(name.count)))
            let glue = ["里面的", "中的", "里的", "上的", "内的", "里面", "里", "中", "内", "的"].first { s.hasPrefix($0) }
            guard glue != nil || suffix != nil else { return nil }
            if let glue { s = tidy(String(s.dropFirst(glue.count))) }
            switch name {
            case "Google Chrome", "GoogleChrome", "谷歌浏览器": browser = "Chrome"
            case "微软浏览器": browser = "Edge"
            case "火狐浏览器": browser = "Firefox"
            default: browser = name
            }
        } else if suffix == nil {
            return nil
        }
        // "已经打开的「蓝鲸计划」": the tab is there already; that is not part of its title.
        if let state = opened.first(where: { s.hasPrefix($0) }) { s = tidy(String(s.dropFirst(state.count))) }
        guard !s.isEmpty, !["新", "新建", "空白", "当前"].contains(s) else { return nil }
        return (browser, s)
    }

    static func phrases(_ kind: Kind, _ raw: String, voice: Bool) -> [TogetherPhrase] {
        switch kind {
        case .switchApp:
            var name = target(raw, voice: voice)
            if let page = tabRequest(name) {
                return [.step(.switchApp(page.browser)), .step(.browserTab(page.title))]
            }
            // "切到已经打开的备忘录": only open apps are gone to anyway.
            if let state = opened.first(where: { name.hasPrefix($0) }), name.count > state.count {
                name = tidy(String(name.dropFirst(state.count)))
            }
            return name.isEmpty ? [] : [.step(.switchApp(name))]
        case .find:
            let text = target(raw, voice: voice)
            if text.isEmpty || pointers.contains(text) { return [] }
            return [.step(.find(text))]
        case .click:
            let text = target(raw, voice: voice)
            if text.isEmpty { return [] }
            if pointers.contains(text) { return [.step(.clickIt)] }
            return [.step(.click(text))]
        case .type:
            let text = literal(raw)
            return text.isEmpty ? [] : [.step(.type(String(text.prefix(CommandParser.maxTypeChars))))]
        case .carry:
            var rest = tidy(raw)
            for verb in carryVerbs where rest.hasPrefix(verb) {
                rest = String(rest.dropFirst(verb.count))
                break
            }
            for word in ["到", "进", "在", "去"] where rest.hasPrefix(word) {
                rest = String(rest.dropFirst(word.count))
                break
            }
            rest = target(rest, voice: voice)
            for tail in ["的输入框", "输入框", "的文本框", "文本框", "里面", "里"] where rest.hasSuffix(tail) && rest.count > tail.count {
                rest = String(rest.dropLast(tail.count))
                break
            }
            var out: [TogetherPhrase] = [.step(.grab)]
            if !rest.isEmpty, !here.contains(rest) { out.append(.step(.switchApp(rest))) }
            out.append(.step(.typeCarried))
            return out
        case .objection:
            // "不是今天，是明天", "不是今天而是明天", "不是，我说的是明天".
            let t = tidy(raw)
            if let r = t.range(of: "是") {
                let before = String(t[..<r.lowerBound])
                let to = replacement(String(t[r.upperBound...]), voice: voice)
                if tidy(before).isEmpty { return [.correct(from: nil, to: to)] }
                if !to.isEmpty { return [.correct(from: old(before), to: to)] }
            }
            return [.correct(from: old(t), to: "")]
        case .wrong:
            // "不对，我说的是明天", "找错了，明天". Alone it is only an objection.
            return [.correct(from: nil, to: replacement(raw, voice: voice))]
        case .replace:
            return [.correct(from: nil, to: target(raw, voice: voice))]
        case .unknown:
            let t = tidy(raw)
            // A follow-up: "那明天呢".
            if t.hasPrefix("那"), t.hasSuffix("呢"), t.count > 2 {
                var x = String(t.dropFirst().dropLast())
                if x.hasPrefix("么") { x.removeFirst() }
                x = tidy(x)
                if !x.isEmpty { return [.correct(from: nil, to: x)] }
            }
            return t.count < 2 ? [] : [.unknown(t)]
        default:
            return []
        }
    }

    /// "不是今天" + "改成明天" is one correction; an objection without a replacement stays an objection.
    static func merged(_ list: [TogetherClause]) -> [TogetherClause] {
        var out: [TogetherClause] = []
        for clause in list {
            if let last = out.last, case .correct(let from, let to) = last.phrase, to.isEmpty {
                var next: String?
                var name = from
                switch clause.phrase {
                case .correct(let other, let value):
                    // "找错了" + "不是今天，是明天" is one correction too, and it keeps the name.
                    if from == nil || other == nil {
                        next = value
                        name = from ?? other
                    }
                case .unknown(let value):
                    next = value
                default:
                    break
                }
                if let next {
                    out[out.count - 1].phrase = .correct(from: name, to: next)
                    continue
                }
            }
            out.append(clause)
        }
        return out.map { clause -> TogetherClause in
            guard case .correct(let from, let to) = clause.phrase, to.isEmpty else { return clause }
            var plain = TogetherClause(phrase: .objection, start: clause.start)
            plain.disputed = from
            return plain
        }
    }
}

/// A regular app that is running now.
public struct TogetherApp: Equatable, Hashable, Sendable {
    public var pid: Int32
    public var name: String
    public var bundleID: String?

    public init(pid: Int32, name: String, bundleID: String? = nil) {
        self.pid = pid
        self.name = name
        self.bundleID = bundleID
    }
}

/// Which running app a spoken name means. Never a guess: one exact match,
/// or the only app the name fits; anything else is ambiguous or not running.
public enum TogetherApps {
    public enum Match: Equatable, Sendable {
        case one(TogetherApp)
        case ambiguous([TogetherApp])
        case none
    }

    /// Common Chinese names and nicknames, by bundle id (lowercased).
    static let aliases: [String: [String]] = [
        "com.apple.notes": ["备忘录", "notes", "便签"],
        "com.apple.ical": ["日历", "calendar"],
        "com.apple.reminders": ["提醒事项", "提醒", "reminders"],
        "com.apple.finder": ["访达", "finder", "文件管理器"],
        "com.apple.safari": ["safari", "浏览器"],
        "com.google.chrome": ["chrome", "谷歌浏览器", "谷歌", "浏览器"],
        "com.microsoft.edgemac": ["edge", "浏览器"],
        "org.mozilla.firefox": ["firefox", "火狐", "浏览器"],
        "company.thebrowser.browser": ["arc", "浏览器"],
        "com.apple.mail": ["邮件", "邮箱", "mail"],
        "com.apple.mobilesms": ["信息", "短信", "messages", "imessage"],
        "com.apple.systempreferences": ["系统设置", "设置", "系统偏好设置", "settings"],
        "com.apple.terminal": ["终端", "terminal"],
        "com.apple.preview": ["预览", "preview"],
        "com.apple.textedit": ["文本编辑", "textedit"],
        "com.apple.music": ["音乐", "music"],
        "com.apple.photos": ["照片", "相册", "photos"],
        "com.apple.calculator": ["计算器", "calculator"],
        "com.apple.maps": ["地图", "maps"],
        "com.apple.stickies": ["便笺"],
        "com.apple.activitymonitor": ["活动监视器"],
        "com.apple.appstore": ["应用商店", "appstore"],
        "com.apple.iwork.pages": ["pages", "文稿"],
        "com.apple.iwork.numbers": ["numbers", "表格"],
        "com.apple.iwork.keynote": ["keynote", "讲演"],
        "com.apple.dt.xcode": ["xcode"],
        "com.tencent.xinwechat": ["微信", "wechat", "weixin"],
        "com.tencent.weworkmac": ["企业微信", "企微", "wecom"],
        "com.tencent.qq": ["qq"],
        "com.alibaba.dingtalkmac": ["钉钉", "dingtalk"],
        "com.bytedance.macos.feishu": ["飞书", "feishu", "lark"],
        "com.electron.lark": ["飞书", "lark"],
        "com.microsoft.word": ["word"],
        "com.microsoft.excel": ["excel", "表格"],
        "com.microsoft.powerpoint": ["powerpoint", "ppt", "幻灯片"],
        "com.microsoft.outlook": ["outlook"],
        "com.kingsoft.wpsoffice.mac": ["wps"],
        "com.microsoft.vscode": ["vscode", "代码编辑器"],
    ]

    static let suffixes = ["应用程序", "应用", "软件", "程序", "窗口", "那边", "这边", "里面", "里", "上", "app"]

    public static func isBrowser(_ app: TogetherApp) -> Bool {
        guard let id = app.bundleID?.lowercased() else { return false }
        return aliases[id]?.contains("浏览器") == true
    }

    /// Reuse the foreground browser. From other apps, prefer Chrome when
    /// present; do not inspect every browser or guess between the others.
    public static func browser(running: [TogetherApp], front: TogetherApp?) -> Match {
        let browsers = running.filter(isBrowser)
        if let front, browsers.contains(front) { return .one(front) }
        let chrome = browsers.filter { $0.bundleID?.lowercased() == "com.google.chrome" }
        if chrome.count == 1 { return .one(chrome[0]) }
        if browsers.count == 1 { return .one(browsers[0]) }
        return browsers.isEmpty ? .none : .ambiguous(browsers)
    }

    /// Letters and digits only, lower case, full-width folded: "备忘录 App" and "备忘录app" are one name.
    public static func key(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The name as said, then without "应用", "里", "那边" after it.
    static func queries(_ spoken: String) -> [String] {
        let full = key(spoken)
        var t = full
        var changed = true
        while changed {
            changed = false
            for s in suffixes where t.hasSuffix(s) && t.count > s.count {
                // "WhatsApp" keeps its "app"; "微信app" does not.
                if s == "app", let before = t.dropLast(s.count).last, before.isASCII { continue }
                t = String(t.dropLast(s.count))
                changed = true
                break
            }
        }
        return (t == full ? [full] : [full, t]).filter { !$0.isEmpty }
    }

    public static func names(_ app: TogetherApp) -> [String] {
        var out = [key(app.name)]
        if let id = app.bundleID?.lowercased(), let extra = aliases[id] { out += extra.map { key($0) } }
        return out.filter { !$0.isEmpty }
    }

    /// A partial name. Latin names only match from their start: "word" is not "1Password".
    static func fits(_ name: String, _ query: String) -> Bool {
        guard name.count >= 2, query.count >= 2 else { return false }
        if query.allSatisfy({ $0.isASCII }) { return name.hasPrefix(query) || query.hasPrefix(name) }
        return name.contains(query) || query.contains(name)
    }

    /// CLI-style nicknames are whole words only. Never launch a tool or
    /// turn a partial match such as “AGY Helper” into an app switch.
    private static let shortNames = ["agy": "com.google.antigravity"]

    public static func resolve(_ spoken: String, running: [TogetherApp]) -> Match {
        let known = running.map { (app: $0, names: names($0)) }
        let asked = queries(spoken)
        for q in asked {
            let bundle = shortNames[q]
            let exact = known.filter { entry in
                entry.names.contains(q) || (bundle != nil && entry.app.bundleID?.lowercased() == bundle)
            }.map { $0.app }
            if exact.count == 1 { return .one(exact[0]) }
            if exact.count > 1 { return .ambiguous(exact) }
            if bundle != nil { return .none }
        }
        guard let q = asked.last else { return .none }
        let loose = known.filter { entry in entry.names.contains { fits($0, q) } }.map { $0.app }
        if loose.count == 1 { return .one(loose[0]) }
        return loose.isEmpty ? .none : .ambiguous(loose)
    }
}

/// What stays manual: the same words the local reader refuses to click
/// (send, delete, pay, authorise and the like).
public enum TogetherSafety {
    static let words = ["发送", "發送", "提交", "删除", "刪除", "移除", "清空", "抹掉", "购买", "購買", "下单", "下單", "付款", "支付",
                        "转账", "轉帳", "发布", "發佈", "發表", "授权", "授權", "允许", "允許", "确认", "確認", "同意", "安装", "安裝",
                        "共享", "分享", "上传", "上傳"]
    static let pattern = #"\b(send|sent|delete|remove|erase|trash|buy|purchase|pay|payment|checkout|order|transfer|wire|publish|post|tweet|"#
        + #"submit|confirm|unsubscribe|uninstall|format|reset|sign\s*out|log\s*out|approve|allow|authorize|install|upload|share|agree)\b"#
    public static let refusal = "发送、删除、付款、授权这类操作请手动完成，一起做不会代点。"

    public static func sensitive(_ label: String) -> Bool {
        let t = label.precomposedStringWithCompatibilityMapping
        let compact = TogetherApps.key(t)
        for word in words where compact.contains(word) { return true }
        return [t, compact].contains { $0.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

/// The recogniser reports the whole transcript every time, rewrites its
/// last words, and keeps earlier sentences after a pause. Only what follows
/// the part already acted on is new.
public enum TogetherTranscript {
    /// `fresh` is true when `text` is a new transcript and not a longer or rewritten `consumed`.
    public static func pending(consumed: String, text: String) -> (pending: String, fresh: Bool) {
        let c = Array(consumed), t = Array(text)
        guard !c.isEmpty else { return (text, false) }
        var same = 0
        while same < c.count, same < t.count, c[same] == t[same] { same += 1 }
        if same == c.count { return (String(t[same...]), false) }
        // Part of what was acted on has been rewritten. Its last characters usually still stand near where they were.
        var size = min(4, c.count)
        while size >= 2 {
            let tail = Array(c[(c.count - size)...])
            let lo = max(0, c.count - size - 6), hi = min(t.count - size, c.count - size + 6)
            if lo <= hi {
                for start in stride(from: hi, through: lo, by: -1) where Array(t[start..<(start + size)]) == tail {
                    return (String(t[(start + size)...]), false)
                }
            }
            size -= 1
        }
        // Same opening, rewritten ending: what was done is done, only the surplus is new.
        if same * 2 >= c.count { return (t.count > c.count ? String(t[c.count...]) : "", false) }
        return (text, true)
    }
}
