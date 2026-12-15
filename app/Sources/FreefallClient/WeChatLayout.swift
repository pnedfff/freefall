import Foundation
import FreefallCore

/// Coordinates are in points relative to a single application window. Only the
/// chosen name and file metadata survive the layout pass; never retain a transcript.
struct ChatWord {
    let text: String
    let box: CGRect

    init(_ text: String, _ box: CGRect) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.box = box
    }

    var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    var compact: String { text.replacingOccurrences(of: " ", with: "").lowercased() }

    func matches(_ name: String) -> Bool {
        // Chinese OCR can insert spaces between glyphs. Never fold punctuation,
        // emoji, case, group sizes, or a partial contact name into an exact match.
        if text == name { return true }
        guard !name.isEmpty, name.unicodeScalars.allSatisfy({ (0x3400...0x9fff).contains($0.value) }) else { return false }
        return text.replacingOccurrences(of: " ", with: "") == name
    }
}

struct ChatCard {
    let name: String
    let size: String
    let box: CGRect

    /// Compare against the card before reading the file, allowing decimal or
    /// binary labels and the rounding implied by the displayed precision.
    func matchesSize(bytes: Int) -> Bool {
        let text = size.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: ".")
        let prefix = text.prefix { $0.isNumber || $0 == "." }
        guard let n = Double(prefix), n > 0 else { return false }
        let precision = prefix.split(separator: ".").dropFirst().first?.count ?? 0
        let unit = text.dropFirst(prefix.count).first
        if unit == "b" || unit == "字" || unit == "位" { return Double(bytes) == n }
        let power = unit == "k" ? 1.0 : unit == "m" ? 2.0 : 3.0
        let quantum = pow(10.0, -Double(precision))
        return [1_000.0, 1_024.0].contains { base in
            let actual = Double(bytes) / pow(base, power)
            return actual >= n - quantum * 0.5 && actual < n + quantum
        }
    }

    func stillMatches(_ other: ChatCard) -> Bool {
        name == other.name && size == other.size &&
            abs(box.midX - other.box.midX) <= 6 && abs(box.midY - other.box.midY) <= 6
    }
}

enum ChatLayout {
    static let helpers = ["文件传输助手", "文件傳輸助手", "檔案傳輸助手", "File Transfer"]
    static let contactSections = ["联系人", "聯絡人", "朋友", "好友", "contacts", "friends"]
    static let featureSections = ["功能", "功能服务", "功能服務", "functions", "features"]
    static let excludedSections = ["群聊", "群組", "聊天记录", "聊天記錄", "最近搜索", "搜一搜", "小程序", "公众号", "频道", "视频号", "文件", "groups", "groupchats", "chathistory", "articles", "officialaccounts", "files"]

    static func header(_ words: [ChatWord], name: String, width: CGFloat) -> ChatWord? {
        // In the main window the search field and its result list are on the left.
        let hits = words.filter { $0.matches(name) && $0.box.minX >= 215 && $0.box.maxX < width - 20 &&
            $0.box.midY >= 12 && $0.box.midY <= 62 && $0.box.minX <= width * 0.70 }
        guard hits.count == 1, let hit = hits.first else { return nil }
        if words.contains(where: { word in
            abs(word.box.midY - hit.box.midY) < 10 && word.box.minX >= hit.box.maxX - 3 &&
                word.box.minX < hit.box.maxX + 35 &&
                word.compact.range(of: #"^[（(]\d+[)）]$"#, options: .regularExpression) != nil
        }) { return nil }
        return hit
    }

    static func searchBox(_ words: [ChatWord], width: CGFloat) -> ChatWord? {
        // Vision sometimes reads the magnifier next to 搜索 as a leading q.
        let matches = words.filter { ["搜索","搜尋","search","q搜索","q搜尋","qsearch","🔍搜索"].contains($0.compact) &&
            $0.box.midY >= 12 && $0.box.midY < 75 && $0.box.minX >= 45 && $0.box.maxX < min(width * 0.49, 425) }
        return matches.count == 1 ? matches.first : nil
    }

    static func hasSearchControls(_ words: [ChatWord]) -> Bool {
        words.contains {
            ["最近搜索", "最近搜尋", "搜索历史", "搜索指定内容", "最近使用", "搜索记录",
             "搜一搜", "searchhistory", "recentsearches"].contains($0.compact)
        }
    }

    static func result(_ words: [ChatWord], name: String) throws -> ChatWord {
        let sections = contactSections + featureSections + excludedSections
        func sectionName(_ word: ChatWord) -> String {
            word.compact.replacingOccurrences(of: #"[(（]\d+[)）]$"#, with: "", options: .regularExpression)
        }
        let headings = words.filter { sections.contains(sectionName($0)) }
        let candidates = words.filter { word in
            guard word.matches(name), let section = headings.filter({
                $0.box.maxY <= word.box.minY + 3 && $0.box.minX <= word.box.minX + 18 &&
                word.box.minX - $0.box.minX < 145
            }).max(by: { $0.box.midY < $1.box.midY }) else { return false }
            guard contactSections.contains(sectionName(section)) ||
                    (helpers.contains(name) && featureSections.contains(sectionName(section))) else { return false }
            return word.box.midY - section.box.midY <= 420
        }
        guard !candidates.isEmpty else { throw PickupIssue.noMatch }
        guard candidates.count == 1 else { throw PickupIssue.ambiguous }
        return candidates[0]
    }

    static func cards(_ words: [ChatWord], header: ChatWord, size: CGSize, allowOutgoing: Bool) -> [ChatCard] {
        let left = header.box.minX - 16
        let markers = words.filter {
            $0.compact.range(of: #"^\d+(?:[.,]\d+)?(?:b|kb|k|mb|m|gb|g|字节|位元組)(?:[·|].*)?$"#, options: .regularExpression) != nil
        }
        var result = [ChatCard]()
        for label in words {
            // Vision confuses lowercase l and uppercase I in the Excel suffix.
            // This is a candidate hint only; the actual file must still be .xlsx.
            let name = label.text.replacingOccurrences(of: #"\.\s+((?i:xlsx|docx))$"#, with: ".$1", options: .regularExpression)
                .replacingOccurrences(of: #"\.\s*x[I1]sx$"#, with: ".xlsx", options: .regularExpression)
            guard let file = WeChatAttachment(name: name), file.isTemplate,
                  label.box.minY > header.box.maxY + 12, label.box.maxY < size.height - 65,
                  label.box.minX > left + 10, label.box.maxX < size.width - 6,
                  allowOutgoing || label.box.minX < left + min(200, (size.width - left) * 0.44) else { continue }
            // A line of chat text containing a filename is not a file card.
            guard let marker = markers.filter({
                $0.box.midY > label.box.midY + 5 && $0.box.midY < label.box.midY + 63 &&
                    abs($0.box.minX - label.box.minX) <= 36
            }).min(by: { $0.box.midY < $1.box.midY }) else { continue }
            guard !name.contains("…"), !name.contains("...") else { continue }
            let card = ChatCard(name: name, size: marker.text, box: label.box)
            if !result.contains(where: { $0.stillMatches(card) }) { result.append(card) }
        }
        return result.sorted { $0.box.midY > $1.box.midY }
    }

    static func approvedMenuAction(in words: [ChatWord], allowDownload: Bool) -> ChatWord? {
        // A transient menu on a text bubble must not be mistaken for a file.
        let fileCommands = ["另存为", "保存为", "存储为", "另存新檔", "下载", "下載", "在访达中显示", "在finder中显示", "在訪達中顯示", "打开文件夹", "下载文件", "另存到", "显示在访达中", "saveas", "download", "showinfinder"]
        guard words.contains(where: { fileCommands.contains($0.compact.trimmingCharacters(in: CharacterSet(charactersIn: ".…"))) }) else { return nil }
        let download = words.filter { ["下载","下載","download"].contains($0.compact) }
        if allowDownload && download.count == 1 { return download[0] }
        let copy = words.filter { ["复制","拷贝","複製","copy"].contains($0.compact) }
        return copy.count == 1 ? copy[0] : nil
    }
}
