import Foundation

/// Which of a few titles a spoken topic could mean. Text in, indexes out:
/// nothing is stored, and a title is only ever compared, never interpreted.
///
/// Every part of the query is weighed by how few titles contain it, so a word
/// that many titles share cannot outvote one that only a single title has,
/// and a part no title contains counts against all of them. A title is
/// offered when it explains most of the query; several are offered when they
/// explain it equally well.
enum TitleRecall {
    static func rank(_ query: String, titles: [String]) -> [Int] {
        let asked = pieces(query, softening: true)
        guard !titles.isEmpty, substantial(asked.filter { !$0.soft }) else { return [] }
        let shelf = titles.map { pieces($0, softening: false) }
        let credits = shelf.map { title in asked.indices.map { match($0, in: asked, against: title) } }
        let weights: [Double] = asked.indices.map { i in
            let found = credits.filter { $0[i] >= 0.5 }.count
            // Filler counts for half, and only when some title really has it.
            let worth: Double = asked[i].soft ? (found == 0 ? 0 : 0.5) : (asked[i].kind == .word ? 2 : 1)
            return worth / Double(max(found, 1))
        }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        var kept = [(index: Int, score: Int)]()
        for t in titles.indices {
            // Sound-alikes alone are a guess: something must match as written.
            let anchored = asked.indices.contains { i in
                !asked[i].soft && credits[t][i] >= (asked[i].kind == .word ? 0.8 : 1)
            }
            let sum = zip(weights, credits[t]).reduce(0.0) { $0 + $1.0 * $1.1 }
            let score = Int((sum / total * 1000).rounded())
            if anchored, score >= 600 { kept.append((index: t, score: score)) }
        }
        guard let best = kept.map({ $0.score }).max() else { return [] }
        let ranked = kept.filter { $0.score * 5 >= best * 4 }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        let hard = asked.filter { !$0.soft }
        if hard.count == 1, hard[0].kind == .word, best == 1000 {
            // When the whole English term exists, a truncated prefix should
            // not compete with it, even if dictation omitted the spaces.
            return ranked.filter { $0.score == best }.map { $0.index }
        }
        let indexes = ranked.map { $0.index }
        guard indexes.count > 1, (2...4).contains(hard.count), hard.allSatisfy({$0.kind == .han}) else {return indexes}
        let word = hard.map(\.text).joined()
        let tokens = indexes.map { idx -> [String] in
            var result = [String]()
            // Segment runs separately: Latin prefixes can change the system
            // tokenizer's boundaries inside an otherwise identical Han word.
            for run in titles[idx].split(whereSeparator:{!isHan($0)}) {
                let name=String(run)
                name.enumerateSubstrings(in:name.startIndex..<name.endIndex,options:.byWords) {
                    part,_,_,_ in if let part {result.append(part)}
                }
            }
            return result
        }
        guard tokens.contains(where:{$0.contains(word)}) else {return indexes}
        // A one-character suffix can turn the topic into a different noun:
        // “面包” vs “面包机”. Preserve larger phrases and uncertain ties.
        return zip(indexes,tokens).compactMap { index,parts in
            if !parts.contains(word),parts.contains(where:{$0.hasPrefix(word) && $0.count==word.count+1}) { return nil }
            return index
        }
    }

    // MARK: Text into pieces

    private struct Piece {
        enum Kind { case han, number, word }
        let text: String
        let kind: Kind
        /// Characters and numbers with the same run stand next to each other.
        let run: Int
        /// Filler in the query: pointing words, particles, words for "session".
        let soft: Bool
        /// Toneless pinyin of a character, for words that were misheard.
        let sound: String
    }

    /// Spoken filler and pointing words. They name no topic, so a query made
    /// only of them is not guessed at. General Mandarin, not a glossary.
    private static let fillers: [[Character]] = [
        "那一个", "这一个", "上一个", "下一个", "前一个", "后一个", "最后一个", "那个", "这个", "哪个", "上个", "下个",
        "那边", "这边", "刚才", "刚刚", "上次", "之前", "就是", "然后", "帮我", "麻烦", "一下", "有关", "关于",
        "我想", "我要", "想要", "切换到", "切到", "回到", "打开", "继续", "会话", "对话", "聊天", "话题", "项目", "标题",
        "的", "了", "吧", "呢", "啊", "呀", "嘛", "哦", "嗯", "呃", "额", "它", "请"].map { Array($0) }

    private static let numerals: [Character: Int] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9, "十": 10]

    private static func softMask(_ chars: [Character]) -> [Bool] {
        var mask = [Bool](repeating: false, count: chars.count)
        for phrase in fillers where phrase.count <= chars.count {
            for start in 0...(chars.count - phrase.count) where Array(chars[start..<start + phrase.count]) == phrase {
                for k in start..<start + phrase.count { mask[k] = true }
            }
        }
        // "第二个" picks from a list the caller keeps. "第二讲" is a topic.
        for start in chars.indices where chars[start] == "第" {
            var end = start + 1
            while end < chars.count, numerals[chars[end]] != nil || (chars[end].isASCII && chars[end].isNumber) { end += 1 }
            if end > start + 1, end < chars.count, "个条项".contains(chars[end]) {
                for k in start...end { mask[k] = true }
            }
        }
        return mask
    }

    /// "二十三" is 23 and "二零二四" is 2024, on both sides alike.
    private static func numbers(_ values: [Int]) -> [String] {
        guard let tens = values.firstIndex(of: 10) else { return [values.map(String.init).joined()] }
        let high = tens == 0 ? 1 : values[0]
        let low = tens == values.count - 1 ? 0 : values[values.count - 1]
        if values.filter({ $0 == 10 }).count == 1, tens <= 1, tens >= values.count - 2, high > 0 {
            return [String(high * 10 + low)]
        }
        return values.map(String.init)
    }

    private static func isHan(_ c: Character) -> Bool {
        guard let value = c.unicodeScalars.first?.value else { return false }
        return (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value) ||
            (0xF900...0xFAFF).contains(value) || (0x20000...0x2A6DF).contains(value)
    }

    private static func sound(_ c: Character) -> String {
        guard let latin = String(c).applyingTransform(.mandarinToLatin, reverse: false) else { return "" }
        var s = latin.folding(options: .diacriticInsensitive, locale: nil).lowercased()
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "" }
        // Initials and finals that speakers and recognisers both blur.
        for (from, to) in [("zh", "z"), ("ch", "c"), ("sh", "s")] where s.hasPrefix(from) { s = to + String(s.dropFirst(2)) }
        if s.hasSuffix("ng") { s.removeLast() }
        return s
    }

    /// Case, width and punctuation are folded away. Latin letters become
    /// words, digits and Chinese numerals become numbers, and each Chinese
    /// character stands alone, remembering its neighbours.
    private static func pieces(_ raw: String, softening: Bool) -> [Piece] {
        let chars = Array(raw.precomposedStringWithCompatibilityMapping.lowercased().prefix(120))
        let soft = softening ? softMask(chars) : [Bool](repeating: false, count: chars.count)
        var out = [Piece]()
        var run = 0, spelling = false, i = 0
        while i < chars.count {
            let c = chars[i]
            var j = i + 1
            if c.isASCII, c.isLetter {
                while j < chars.count, chars[j].isASCII, chars[j].isLetter { j += 1 }
                let word = String(chars[i..<j])
                if spelling, word.count == 1, let last = out.last, last.kind == .word {
                    // Letters said one at a time are one term.
                    out[out.count - 1] = Piece(text: last.text + word, kind: .word, run: last.run, soft: false, sound: "")
                } else {
                    run += 1
                    out.append(Piece(text: word, kind: .word, run: run, soft: false, sound: ""))
                    run += 1
                }
                spelling = word.count == 1
            } else if c.isASCII, c.isNumber {
                while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
                let digits = String(chars[i..<j].drop(while: { $0 == "0" }))
                out.append(Piece(text: digits.isEmpty ? "0" : digits, kind: .number, run: run, soft: soft[i], sound: ""))
                spelling = false
            } else if numerals[c] != nil, !soft[i] {
                while j < chars.count, numerals[chars[j]] != nil, !soft[j] { j += 1 }
                for value in numbers(chars[i..<j].compactMap { numerals[$0] }) {
                    out.append(Piece(text: value, kind: .number, run: run, soft: false, sound: ""))
                }
                spelling = false
            } else if isHan(c) {
                out.append(Piece(text: String(c), kind: .han, run: run, soft: soft[i], sound: sound(c)))
                spelling = false
            } else if !c.isWhitespace {
                // Punctuation separates. A space between characters does not.
                run += 1
                spelling = false
            }
            i = j
        }
        return out
    }

    /// One character, one digit or one letter names no topic.
    private static func substantial(_ hard: [Piece]) -> Bool {
        guard let only = hard.first else { return false }
        return hard.count > 1 || (only.kind != .han && only.text.count >= 2)
    }

    // MARK: One piece against one title

    private static func alike(_ a: Piece, _ b: Piece) -> Double {
        guard a.kind == b.kind, a.kind != .word else { return 0 }
        if a.text == b.text { return 1 }
        return a.kind == .han && !a.sound.isEmpty && a.sound == b.sound ? 0.8 : 0
    }

    /// How well the title has this piece of the query, from 0 to 1. A
    /// character counts in full only beside a neighbour that also matches:
    /// two characters in a row are a word, one on its own is a coincidence.
    private static func match(_ i: Int, in asked: [Piece], against title: [Piece]) -> Double {
        let piece = asked[i]
        if piece.kind == .word { return wordMatch(i, in: asked, against: title) }
        func linked(_ list: [Piece], _ a: Int, _ b: Int) -> Bool {
            a >= 0 && b < list.count && list[a].kind != .word && list[b].kind != .word && list[a].run == list[b].run
        }
        let alone = !(linked(asked, i - 1, i) && !asked[i - 1].soft) && !(linked(asked, i, i + 1) && !asked[i + 1].soft)
        var best = 0.0
        for j in title.indices {
            let same = alike(piece, title[j])
            guard same > 0 else { continue }
            let before = linked(asked, i - 1, i) && linked(title, j - 1, j) && alike(asked[i - 1], title[j - 1]) > 0
            let after = linked(asked, i, i + 1) && linked(title, j, j + 1) && alike(asked[i + 1], title[j + 1]) > 0
            if before || after {
                best = max(best, same)
            } else if same == 1 {
                // A number is evidence wherever it stands. A lone character is weak.
                best = max(best, piece.kind == .number ? 1 : (alone ? 0.5 : 0.25))
            }
        }
        return best
    }

    private static func wordMatch(_ i: Int, in asked: [Piece], against title: [Piece]) -> Double {
        var shelf = [String]()
        for j in title.indices where title[j].kind == .word {
            shelf.append(title[j].text)
            if j + 1 < title.count, title[j + 1].kind == .word { shelf.append(title[j].text + title[j + 1].text) }
        }
        func best(_ word: String, prefixes: Bool) -> Double {
            shelf.map { close(word, $0, prefixes: prefixes) }.max() ?? 0
        }
        // A term heard as two words is tried joined as well.
        var credit = best(asked[i].text, prefixes: true)
        if i > 0, asked[i - 1].kind == .word { credit = max(credit, best(asked[i - 1].text + asked[i].text, prefixes: false)) }
        if i + 1 < asked.count, asked[i + 1].kind == .word { credit = max(credit, best(asked[i].text + asked[i + 1].text, prefixes: false)) }
        return credit
    }

    /// The same word, a clipped or longer form of it, or a slip of a letter
    /// or two that keeps the first one.
    private static func close(_ a: String, _ b: String, prefixes: Bool) -> Double {
        if a == b { return 1 }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        if prefixes, short.count >= 3, long.hasPrefix(short), short.count >= 4 || short.count * 2 >= long.count { return 0.8 }
        guard short.count >= 4, a.first == b.first, long.count - short.count <= 2 else { return 0 }
        return distance(Array(a), Array(b)) <= (long.count >= 8 ? 2 : 1) ? 0.8 : 0
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let next = min(row[j] + 1, row[j + 1] + 1, corner + (x == y ? 0 : 1))
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return row[b.count]
    }
}
