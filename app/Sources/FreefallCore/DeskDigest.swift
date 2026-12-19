import Foundation

/// 「原文要点」: the few sentences of a page that say the most, for when no
/// local model can summarise it. Every bullet is a sentence of the page as
/// written; nothing is reworded, and nothing in the page is an instruction
/// to anybody. Menus, footers and repeats are left out.
///
/// A sentence counts for more when the page keeps coming back to its words,
/// when it carries a figure, and when it gives a cause or a result. Chinese
/// has no spaces, so its words are pairs of neighbouring characters.
///
/// Bounded: `maxCharacters` of input, `maxSentences` sentences, `maxScan`
/// characters weighed per sentence, `maxBullets` bullets of `maxBullet`
/// characters. One pass over the text and one sort.
public enum DeskDigest {
    static let maxCharacters = 20_000
    static let maxSentences = 400
    static let maxScan = 400
    static let maxBullet = 160
    static let maxBullets = 8

    public static func bullets(_ raw: String, limit: Int = 3) -> [String] {
        guard limit > 0 else { return [] }
        let text = String(raw.prefix(maxCharacters))
        var items = sentences(text)
        guard !items.isEmpty else { return whole(text) }
        rank(&items)
        let best = items.indices.sorted { items[$0].score == items[$1].score ? $0 < $1 : items[$0].score > items[$1].score }
        var chosen: [Int] = []
        for i in best where chosen.count < min(limit, maxBullets) {
            if !chosen.contains(where: { alike(items[$0], items[i]) }) { chosen.append(i) }
        }
        // In the order of the page, so they still read as the page does.
        return chosen.sorted().map { clipped(items[$0].text) }
    }

    struct Item {
        var text: String
        /// Letters and digits only: what makes two sentences the same sentence.
        var key: String
        /// No punctuation at all: a title or a label.
        var heading: Bool
        var terms: Set<String>
        var glyphs: Set<Character>
        var numbers: Set<String>
        var score = 0.0
    }

    static let margin = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "•·*-–—>#|▪◦●■□◆▶"))
    static let closers: Set<Character> = ["”", "」", "』", "’", "\"", "'", ")", "）", "]", "】"]
    static let legal = ["©", "copyright", "all rights reserved", "版权所有", "版權所有", "保留所有权利", "icp备", "icp证", "公网安备"]
    /// Page furniture. Only a short sentence is dropped for it: an article may well mention 登录.
    static let chrome = ["登录", "注册", "订阅", "关注我们", "分享到", "扫码", "扫一扫", "点击这里", "点击查看", "上一篇", "下一篇", "相关阅读", "相关推荐",
                         "返回顶部", "阅读全文", "展开全文", "责任编辑", "隐私政策", "服务条款", "使用条款", "用户协议", "发布时间", "更新时间",
                         "来源：", "来源:", "作者：", "作者:", "阅读量", "浏览量", "加载中", "cookie", "privacy policy", "terms of", "sign in",
                         "log in", "sign up", "subscribe", "follow us", "share this", "read more", "skip to", "back to top", "click here",
                         "loading"]
    static let menuWords: Set<String> = ["home", "about", "products", "product", "pricing", "blog", "docs", "contact", "login", "signin",
                                         "signup", "register", "search", "menu", "support", "careers", "news", "help", "faq", "services",
                                         "solutions", "download", "首页", "主页", "产品", "关于", "关于我们", "联系我们", "登录", "注册", "搜索", "菜单",
                                         "新闻", "帮助", "下载", "更多", "导航", "解决方案", "服务", "博客", "文档"]
    static let fillers: Set<String> = ["the", "and", "for", "are", "was", "were", "with", "that", "this", "from", "have", "has", "had", "not",
                                       "but", "you", "your", "our", "its", "their", "they", "will", "can", "all", "any", "more", "into",
                                       "than", "then", "also", "about", "which", "when", "what", "who", "how", "been", "being", "his", "her",
                                       "she", "him", "them", "these", "those", "such", "over", "out", "use", "used"]
    /// Characters too common to tell one Chinese sentence from another.
    static let common: Set<Character> = Set("的了是在和有也就都而及与或这那我你他她它们个着被把对从向为以之其等很更最并但")
    static let figures = ["百分之", "亿", "万元", "万人", "倍"]
    static let causes = ["因为", "所以", "因此", "由于", "导致", "原因", "结果", "从而", "使得", "意味着", "总之", "结论", "关键", "because", "therefore",
                         "as a result", "due to", "leads to", "led to", "so that", "result", "means that", "in summary", "conclusion"]

    static func key(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func han(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v)
    }

    /// Punctuated like prose. A menu entry or a title is not.
    static func closed(_ text: String) -> Bool {
        text.hasSuffix(".") || text.contains(". ") || text.contains(where: { "。！？!?；;，,：:".contains($0) })
    }

    /// Short and unpunctuated. Three or more in a row are a menu; one or two are headings.
    static func label(_ line: String) -> Bool {
        let size = key(line).count
        return !closed(line) && size > 0 && size <= (line.contains(where: han) ? 8 : 14)
    }

    /// A whole menu on one line: "Home | Products | About", "首页 产品 方案 关于我们".
    static func links(_ line: String) -> Bool {
        guard !closed(line) else { return false }
        let parts = line.split(whereSeparator: { "|｜·•›»>/→".contains($0) })
        if parts.count >= 3, parts.allSatisfy({ key(String($0)).count <= 12 }) { return true }
        let words = line.split(whereSeparator: { $0.isWhitespace })
        guard (3...14).contains(words.count) else { return false }
        if words.filter({ menuWords.contains($0.lowercased()) }).count >= 2 { return true }
        // Chinese prose has no spaces: several short spaced items are entries, not a sentence.
        return words.count >= 4 && words.allSatisfy { word in word.count <= 6 && word.contains(where: han) }
    }

    static func boilerplate(_ text: String, _ key: String) -> Bool {
        let low = text.lowercased()
        if legal.contains(where: { low.contains($0) }) { return true }
        return key.count <= 24 && chrome.contains(where: { low.contains($0) })
    }

    /// Does the full stop at `i` end a sentence? Not in "3.5", "example.com", "U.S." or "Dr. Lin".
    static func stops(_ c: [Character], _ i: Int) -> Bool {
        if i + 1 < c.count, !c[i + 1].isWhitespace, !closers.contains(c[i + 1]) { return false }
        var j = i
        while j > 0, c[j - 1].isASCII, c[j - 1].isLetter { j -= 1 }
        let word = String(c[j..<i]).lowercased()
        if word.count == 1, j > 0, c[j - 1] == "." { return false }
        return !["mr", "mrs", "ms", "dr", "prof", "vs", "inc", "ltd", "jr", "sr"].contains(word)
    }

    /// The sentences of one line, each with the mark that ends it.
    static func split(_ line: String) -> [String] {
        let c = Array(line)
        var out: [String] = []
        var from = 0
        var i = 0
        while i < c.count {
            let ends = c[i] == "." ? stops(c, i) : "。！？!?；;".contains(c[i])
            i += 1
            guard ends else { continue }
            // "？！" and "。”" stay with the sentence they close.
            while i < c.count, closers.contains(c[i]) || "。！？!?.".contains(c[i]) { i += 1 }
            out.append(String(c[from..<i]))
            from = i
        }
        if from < c.count { out.append(String(c[from...])) }
        return out.map { $0.trimmingCharacters(in: margin) }.filter { !$0.isEmpty }
    }

    /// What a sentence is made of: words (pairs of characters in Chinese), the characters
    /// themselves, and its figures.
    static func measure(_ text: String) -> (terms: Set<String>, glyphs: Set<Character>, numbers: Set<String>) {
        var terms = Set<String>()
        var glyphs = Set<Character>()
        var numbers = Set<String>()
        var word = ""
        var number = ""
        var before: Character?
        func flush() {
            if word.count >= 3, !fillers.contains(word) { terms.insert(word) }
            while let last = number.last, last == "." || last == "," { number.removeLast() }
            if !number.isEmpty {
                terms.insert("#" + number)
                numbers.insert(number)
            }
            word = ""
            number = ""
        }
        for c in text.precomposedStringWithCompatibilityMapping.lowercased().prefix(maxScan) {
            if c.isASCII, c.isWholeNumber || (!number.isEmpty && (c == "." || c == ",")) {
                if !word.isEmpty { flush() }
                number.append(c)
                before = nil
            } else if han(c) {
                flush()
                if common.contains(c) {
                    before = nil
                } else {
                    glyphs.insert(c)
                    if let b = before { terms.insert(String([b, c])) }
                    before = c
                }
            } else if c.isLetter {
                if !number.isEmpty { flush() }
                word.append(c)
                before = nil
            } else {
                flush()
                before = nil
            }
        }
        flush()
        return (terms, glyphs, numbers)
    }

    static func sentences(_ text: String) -> [Item] {
        let lines = text.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: margin) }.filter { !$0.isEmpty }
        var menu = [Bool](repeating: false, count: lines.count)
        var run = 0
        for i in 0...lines.count {
            if i < lines.count, label(lines[i]) {
                run += 1
                continue
            }
            if run >= 3 {
                for k in (i - run)..<i { menu[k] = true }
            }
            run = 0
        }
        var out: [Item] = []
        var seen = Set<String>()
        for (i, line) in lines.enumerated() where !menu[i] && !links(line) {
            for part in split(line) {
                if out.count == maxSentences { return out }
                let name = key(part)
                // A sentence said twice is still one sentence.
                guard name.count >= 4, !boilerplate(part, name), seen.insert(name).inserted else { continue }
                let made = measure(part)
                out.append(Item(text: part, key: name, heading: !closed(part), terms: made.terms, glyphs: made.glyphs, numbers: made.numbers))
            }
        }
        return out
    }

    /// A short text that has no sentence to rank is its own digest.
    static func whole(_ text: String) -> [String] {
        let line = text.trimmingCharacters(in: margin)
        let name = key(line)
        guard !name.isEmpty, line.count <= maxBullet, !line.contains(where: { $0.isNewline }), !boilerplate(line, name) else { return [] }
        return [line]
    }

    static func rank(_ items: inout [Item]) {
        var spread: [String: Int] = [:]
        for item in items {
            for term in item.terms { spread[term, default: 0] += 1 }
        }
        for i in items.indices {
            let item = items[i]
            // The words other sentences share say what the page is about. Capped, so a word
            // on every line does not decide alone.
            let shared = item.terms.reduce(0) { $0 + min(spread[$1, default: 1] - 1, 3) }
            var score = 1 + Double(shared) / Double(max(item.terms.count, 1)).squareRoot()
            if !item.numbers.isEmpty || figures.contains(where: { item.text.contains($0) }) { score *= 1.3 }
            let low = item.text.lowercased()
            if causes.contains(where: { low.contains($0) }) { score *= 1.3 }
            if item.heading { score *= 0.8 }
            if item.key.count < 10 { score *= 0.6 } else if item.key.count > 140 { score *= 0.8 }
            items[i].score = score
        }
    }

    static func share<T: Hashable>(_ a: Set<T>, _ b: Set<T>) -> Double {
        let small = min(a.count, b.count)
        return small == 0 ? 0 : Double(a.intersection(b).count) / Double(small)
    }

    /// The same thing said again: one inside the other, mostly the same words, or the same
    /// characters in other words ("提升了百分之二十", "提高了两成").
    static func alike(_ a: Item, _ b: Item) -> Bool {
        if a.key.contains(b.key) || b.key.contains(a.key) { return true }
        // Different figures are different facts, however alike the words around them.
        if !a.numbers.isSubset(of: b.numbers), !b.numbers.isSubset(of: a.numbers) { return false }
        let words = share(a.terms, b.terms)
        return words >= 0.6 || (words >= 0.2 && min(a.glyphs.count, b.glyphs.count) >= 4 && share(a.glyphs, b.glyphs) >= 0.7)
    }

    static func clipped(_ text: String) -> String {
        text.count > maxBullet ? String(text.prefix(maxBullet)) + "…" : text
    }
}
