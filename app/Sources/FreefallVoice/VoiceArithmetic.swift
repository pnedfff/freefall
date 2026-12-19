import Foundation

/// Qwen chooses which amounts belong together. Swift does the arithmetic.
/// The language has no variables, functions, string values or external calls.
struct VoiceCalculation: Equatable, Sendable {
    let label: String
    let expression: String
    let value: Decimal

    var percent: Bool { expression.hasSuffix("*100") && expression.contains("/") }
    var displayedValue: String {
        var original = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &original, 4, .plain)
        return NSDecimalNumber(decimal: rounded).stringValue + (percent ? "%" : "")
    }
    var line: String {
        let visible = expression.replacingOccurrences(of: "*", with: " × ").replacingOccurrences(of: "/", with: " ÷ ")
        return "\(label)：\(visible) = \(displayedValue)"
    }

    static func material(_ rows: [Self]) -> String {
        guard !rows.isEmpty else { return "" }
        var list = rows.map(\.line)
        if rows.count > 1 && rows.allSatisfy(\.percent) {
            let order = rows.sorted { $0.value > $1.value }
            if let hi = order.first, let lo = order.last, hi.value > lo.value {
                list.append("最高值：" + order.filter { $0.value == hi.value }.map(\.label).joined(separator:"、") + " " + hi.displayedValue)
            }
        }
        return list.joined(separator: "\n")
    }
}

struct VoiceNeedsDetail: Error {
    let question: String
    init(_ question: String) { self.question = question }
}

enum VoiceArithmetic {
    static func clarification(for request: String, previous: [VoiceCalculation]) -> String? {
        guard previous.count > 1, request.contains(where: \.isNumber),
              ["有误","错了","更正","应该是","修正","改为"].contains(where: request.contains) else { return nil }
        let labels = previous.map(\.label)
        var names = labels
        while names.allSatisfy({ $0.count > 1 }), let end = names.first?.last, names.allSatisfy({ $0.last == end }) {
            names = names.map { String($0.dropLast()) }
        }
        guard Set(names).count > 1, !names.contains(where: request.contains) else { return nil }
        return "要改的是哪一项？请把名称和新数值一起说，比如「" + labels[0] + "改为…」。"
    }

    /// Do not present invented amounts or headcounts in a transactional
    /// draft, even if the surrounding prose is well formed.
    static func monetaryContext(_ evidence: String) -> Bool {
        evidence.contains(where: \.isNumber) &&
            ["元","费用","收款","转我","付款","报价","分摊","均分","平分","货款","垫","单价","总价"].contains(where: evidence.contains)
    }

    static func containsUnverifiedAmount(_ answer: String, evidence: String, rows: [VoiceCalculation]) -> Bool {
        guard monetaryContext(evidence) else { return false }
        let trusted = numbers(in: evidence, conversions: false).union(rows.map(\.value))
        let normalized = answer.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: " ", with: "")
        let ns = normalized as NSString
        let pattern = #"(?:[0-9]+(?:\.[0-9]+)?|[零〇一二两三四五六七八九十百千万]+)(?=个人|人|位同事|元|块钱|美元|箱|件|台)"#
        let amounts = try! NSRegularExpression(pattern: pattern)
        return amounts.matches(in: normalized, range: NSRange(location: 0, length: ns.length)).contains {
            let label = ns.substring(with: $0.range)
            return !numbers(in: label, conversions: false).isSubset(of: trusted)
        }
    }

    static func relevant(_ request: String, earlier: [String], source: String) -> Bool {
        let requiresMath = ["算","多少","几小时","百分比","合计","一共","平均","比率","总价","各付","均分","平分","分摊","总共","每人","各自","占比","总数"]
        let correction = ["有误","改为","换成","更正","改成","错了","其实","应该是","改过来","变成"]
        let history = earlier.joined(separator: "。")
        guard requiresMath.contains(where: request.contains) ||
                (correction.contains(where: request.contains) && requiresMath.contains(where: history.contains)) else { return false }
        return (request + history + source).filter { $0.isNumber }.count >= 2
    }

    /// Numbers in model-written prose are not evidence. Use the input
    /// and the user's own revisions, plus named unit conversions only.
    static func numbers(in evidence: String, conversions: Bool = true) -> Set<Decimal> {
        let text = String(evidence.prefix(5200)).precomposedStringWithCompatibilityMapping
        let format = NumberFormatter()
        format.locale = Locale(identifier: "zh_CN")
        format.numberStyle = .spellOut
        var accepted: Set<Decimal> = conversions ? [0, 1] : []
        let ns = text as NSString
        let regex = try! NSRegularExpression(pattern: #"[0-9]+(?:\.[0-9]+)?|[零〇一二两三四五六七八九十百千万]+"#)
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let raw = ns.substring(with: m.range)
            guard raw.count <= 16 else { continue }
            let value = raw.first?.isASCII == true ? Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
                                                    : format.number(from: raw)?.decimalValue
            if let value {
                accepted.insert(value)
                let rest = ns.substring(from: NSMaxRange(m.range))
                if rest.hasPrefix("个半") { accepted.insert(value + Decimal(string: "0.5")!) }
            }
        }
        if text.contains("半") { accepted.insert(Decimal(string: "0.5")!) }
        guard conversions else { return accepted }
        if ["天","小时","分钟","分半","秒"].contains(where: text.contains) { accepted.formUnion([24,60]) }
        if ["周","星期","礼拜"].contains(where: text.contains) { accepted.formUnion([2,5,7]) }
        if ["%","率","占比","百分","比例"].contains(where: text.contains) { accepted.insert(100) }
        return accepted
    }

    static func evaluate(_ formulas: String, evidence: String) -> [VoiceCalculation] {
        let pieces = formulas.split(separator: ";", omittingEmptySubsequences: false)
        guard formulas.count <= 500, (1...6).contains(pieces.count) else { return [] }
        let accepted = numbers(in: evidence)
        var rows = [VoiceCalculation]()
        for piece in pieces {
            let fields = piece.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 2, (1...10).contains(fields[0].count), fields[0].contains(where: \.isLetter),
                  fields[0].allSatisfy({ $0.isLetter || $0.isNumber }),
                  (1...120).contains(fields[1].count) else { return [] }
            let expr = String(fields[1])
            var parser = Expression(chars: Array(expr), allowed: accepted)
            guard let value = parser.parse(), !value.isNaN, abs(value) < 1_000_000_000_000 else { return [] }
            rows.append(VoiceCalculation(label: String(fields[0]), expression: expr, value: value))
        }
        return rows.contains(where: { $0.expression.contains(where: { "+-*/".contains($0) }) }) ? rows : []
    }

    private struct Expression {
        let chars: [Character]
        let allowed: Set<Decimal>
        var index = 0
        var operations = 0
        var current: Character? { index < chars.count ? chars[index] : nil }

        mutating func parse() -> Decimal? {
            let answer = sum(0)
            return index == chars.count && operations <= 18 ? answer : nil
        }

        mutating func sum(_ depth: Int) -> Decimal? {
            guard var value = product(depth) else { return nil }
            while let op = current, op == "+" || op == "-" {
                index += 1
                operations += 1
                guard let amount = product(depth) else { return nil }
                value = op == "+" ? value + amount : value - amount
            }
            return value
        }

        mutating func product(_ depth: Int) -> Decimal? {
            guard var value = term(depth) else { return nil }
            while let op = current, op == "*" || op == "/" {
                index += 1
                operations += 1
                guard let amount = term(depth), op != "/" || amount != 0 else { return nil }
                value = op == "*" ? value * amount : value / amount
                if value.isNaN || abs(value) >= 1_000_000_000_000 { return nil }
            }
            return value
        }

        mutating func term(_ depth: Int) -> Decimal? {
            if current == "(" {
                index += 1
                guard depth < 2, let result = sum(depth + 1), current == ")" else { return nil }
                index += 1
                return result
            }
            let start = index
            while let c = current, c.isASCII && c.isNumber { index += 1 }
            guard index > start else { return nil }
            if current == "." {
                index += 1
                let point = index
                while let c = current, c.isASCII && c.isNumber { index += 1 }
                guard index > point else { return nil }
            }
            guard index - start <= 16, let value = Decimal(string: String(chars[start..<index]), locale: Locale(identifier: "en_US_POSIX")),
                  allowed.contains(value) else { return nil }
            return value
        }
    }
}
