import Foundation

/// A spoken request about the reading voice. It matches only an explicit
/// request to change the voice, or an answer inside the voice list such a
/// request opened. "第二个" on its own, or anything about sessions, is never
/// a voice change. The change itself is local: nothing is sent anywhere.
enum TonePhrase: Equatable {
    /// One voice was named or described.
    case pick(VoiceTone)
    /// Several fit: open the list, narrowed to these.
    case browse([VoiceTone])
    /// Inside the list: leave the voice as it is.
    case keep
    /// Inside the list: a number that is not on it.
    case missing
    /// Inside the list: read it again.
    case again
    case none

    private static let nouns = ["音色", "声音", "嗓音", "声线"]
    private static let verbs = ["切换到", "切换成", "切换为", "换成", "换个", "换一个", "换一种", "切换", "切到", "切成",
                                "改成", "改用", "改为", "换", "用"]

    private static func normal(_ sentence: String) -> String {
        var k = TurnText.key(sentence)
        for lead in RoutePhrase.leads where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        // Dictation writes "女生" for "女声" as often as not.
        for (heard, meant) in [("女生", "女声"), ("男生", "男声"), ("女的", "女声"), ("男的", "男声")] {
            k = k.replacingOccurrences(of: heard, with: meant)
        }
        return k
    }

    /// The voices a description fits, or nil when it also says something
    /// that has nothing to do with voices.
    private static func match(_ words: String, among list: [VoiceTone]) -> [VoiceTone]? {
        var left = words
        for tone in VoiceTone.allCases {
            for word in [tone.words] + tone.cues + [tone.trait] { left = left.replacingOccurrences(of: word, with: "") }
        }
        for word in ["男声", "女声", "另一个", "一个", "一种", "别的", "另外", "其他", "那个", "这个", "个", "的"] {
            left = left.replacingOccurrences(of: word, with: "")
        }
        guard left.isEmpty else { return nil }
        let male = words.contains("男声"), female = words.contains("女声")
        let named = list.filter { tone in words.contains(tone.words) || tone.cues.contains(where: words.contains) }
        if !named.isEmpty { return named }
        let alike = list.filter { tone in
            words.contains(tone.trait) && (male == female || male == tone.male)
        }
        if !alike.isEmpty { return alike }
        if male != female { return list.filter { $0.male == male } }
        return list
    }

    private static func mentionsVoice(_ words: String) -> Bool {
        words.contains("男声") || words.contains("女声") || VoiceTone.allCases.contains { tone in
            words.contains(tone.trait) || tone.cues.contains(where: words.contains)
        }
    }

    static func parse(_ sentence: String) -> TonePhrase {
        var k = normal(sentence)
        guard !k.isEmpty, k.count <= 22 else { return .none }
        if ["不要", "别", "不用", "不想", "先不", "为什么", "怎么"].contains(where: k.hasPrefix) || k.hasSuffix("吗") { return .none }
        for lead in ["把", "将"] where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        for lead in ["回复的", "朗读的", "说话的", "你的", "回复", "朗读"] where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        var voiced = false
        if let noun = nouns.first(where: k.hasPrefix) {
            k.removeFirst(noun.count)
            voiced = true
        }
        if k.hasPrefix("给我") { k.removeFirst(2) }
        guard let verb = verbs.first(where: k.hasPrefix) else { return .none }
        k.removeFirst(verb.count)
        for tail in ["吧", "好了", "试试", "试一下", "看看"] where k.hasSuffix(tail) { k.removeLast(tail.count) }
        if let tail = ["来朗读", "来读", "来说", "朗读", "说话", "读"].first(where: k.hasSuffix) { k.removeLast(tail.count) }
        if let noun = (nouns.map { "的" + $0 } + nouns).first(where: k.hasSuffix) {
            k.removeLast(noun.count)
            voiced = true
        }
        guard let fits = match(k, among: VoiceTone.allCases), !fits.isEmpty else { return .none }
        // "换一个" alone says nothing about voices.
        guard voiced || fits.count < VoiceTone.allCases.count else { return .none }
        return fits.count == 1 ? .pick(fits[0]) : .browse(fits)
    }

    /// An answer inside the voice list: a number, a name or a description.
    /// A number counts within the list that is shown. Anything that speaks
    /// of a session is not an answer here, number or not.
    static func choice(_ sentence: String, from list: [VoiceTone]) -> TonePhrase {
        let k = normal(sentence)
        if ["会话", "对话", "绘画", "工具"].contains(where: k.contains) { return .none }
        switch RoutePhrase.parse(sentence, selecting: true) {
        case .ordinal(let n): return list.indices.contains(n - 1) ? .pick(list[n - 1]) : .missing
        case .last: return list.last.map { TonePhrase.pick($0) } ?? TonePhrase.none
        case .cancel: return .keep
        case .again: return .again
        default: break
        }
        guard k.count <= 12, mentionsVoice(k) else { return .none }
        // Inside what is shown first; "男声" in a list of women's voices
        // turns to the men's instead of ending the choice.
        var fits = match(k, among: list) ?? []
        if fits.isEmpty { fits = match(k, among: VoiceTone.allCases) ?? [] }
        guard !fits.isEmpty else { return .none }
        return fits.count == 1 ? .pick(fits[0]) : .browse(fits)
    }

    /// The first, short question. The voices themselves are on the screen,
    /// and are read out only once the choice is narrower or on request.
    static let prompt = "想要哪种声音？可以说男声、女声、特点，或者序号。"

    /// Short names only, numbered as they are shown.
    static func narration(_ list: [VoiceTone]) -> String {
        let numbers = ["一", "二", "三", "四", "五", "六", "七", "八", "九"]
        return zip(numbers, list).map { $0 + "，" + $1.words }.joined(separator: "。") + "。说序号或名字，或说取消。"
    }
}
