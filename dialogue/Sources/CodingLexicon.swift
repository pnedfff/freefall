import Foundation

/// One turn of hot-word hints for the on-device recogniser. A pure function:
/// nothing is stored, learned or sent anywhere, and no transcript is rewritten
/// here. The caller's names come first, then terms from the assistant's latest
/// short reply, then a few fixed terms while there is room.
enum CodingLexicon {
    static let limit = 30
    static let baseLimit = 14
    static let recentLimit = 10
    static let lengths = 2...48

    /// Offered every turn while there is room, in this order.
    static let fixed = ["API", "JSON", "Git", "GitHub", "Python", "JavaScript", "TypeScript", "Swift",
                        "SQL", "Docker", "npm", "Xcode"]

    static func hints(base: [String], recentAssistantText: String) -> [String] {
        var out = [String]()
        var seen = Set<String>()
        func add(_ term: String) -> Bool {
            guard out.count < limit, lengths.contains(term.count),
                  seen.insert(term.lowercased()).inserted else { return false }
            out.append(term)
            return true
        }
        for raw in base where out.count < baseLimit {
            if let name = appName(raw) { _ = add(name) }
        }
        var fresh = 0
        for term in terms(in: recentAssistantText) where fresh < recentLimit {
            if add(term) { fresh += 1 }
        }
        for term in fixed { _ = add(term) }
        return out
    }

    // MARK: What counts as a term

    private static let scanLimit = 2000
    private static let termLimit = 24

    /// Plain words worth a hint only because they are known names. However
    /// they were typed, they are offered the way they are written here.
    private static let anyCase: [String: String] = Dictionary(
        ["API", "JSON", "YAML", "SQL", "CLI", "SDK", "HTTP", "HTTPS", "Git", "GitHub", "GitLab", "Python",
         "JavaScript", "TypeScript", "Kotlin", "Docker", "Kubernetes", "Redis", "MySQL", "PostgreSQL", "SQLite",
         "MongoDB", "Linux", "Xcode", "Homebrew", "Django", "Flutter", "npm", "pnpm", "pip", "kubectl", "nginx",
         "pytest", "grep", "bash", "zsh", "vim", "curl", "regex", "async", "await", "utf8", "base64", "sha256",
         "md5", "k8s", "i18n", "x86"].map { ($0.lowercased(), $0) },
        uniquingKeysWith: { first, _ in first })

    /// Names that are ordinary English in lower case ("swift", "react"),
    /// or too short to recognise by shape. Only this exact spelling counts.
    private static let exactCase: Set<String> = [
        "Swift", "Java", "Rust", "Ruby", "Dart", "React", "Vue", "Angular", "Svelte", "Node", "Deno", "Flask",
        "Rails", "Spring", "Vite", "Jest", "Markdown", "Webpack", "Cargo", "Yarn", "iOS", "macOS", "gRPC", "S3"]

    /// Capitals that are not abbreviations of anything technical.
    private static let dullCapitals: Set<String> = [
        "OK", "TODO", "NOTE", "ERROR", "WARN", "INFO", "DEBUG", "FIXME", "YES", "NO", "AM", "PM", "PS", "FYI",
        "ID", "IT", "TV", "PC", "VS", "NEW", "THE", "AND", "NOT"]

    /// Capitalised words that turn up inside Chinese sentences without being names.
    private static let dullWords: Set<String> = [
        "app", "mac", "hi", "hello", "yes", "no", "okay", "email", "demo", "logo", "plan", "offer", "the",
        "this", "and", "for", "you", "please", "sorry", "thanks"]

    /// What comes right after one of these is a credential or an account, not a term.
    private static let labels = ["密码", "密钥", "口令", "令牌", "验证码", "账号", "帐号", "用户名",
                                 "password", "passwd", "secret", "token", "apikey", "api key", "key"]

    private static let slashPair = "^[A-Z]{1,5}/[A-Z]{1,5}$"

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// A URL, an address, a path or the usual shapes of a key. Never a hint.
    private static func sensitive(_ value: String) -> Bool {
        let s = value.lowercased()
        if s.contains("://") || s.hasPrefix("www.") || s.contains("@") || s.contains("=") { return true }
        if s.contains("\\") || s.hasPrefix("~") || s.hasPrefix("/") || s.hasPrefix("./") || s.hasPrefix("../") { return true }
        if s.contains("/"), !matches(value, slashPair) { return true }
        if matches(s, #"[a-z0-9]\.(com|org|net|io|dev|cn|ai|app|co|me|xyz|edu|gov)([/:.]|$)"#) { return true }
        return matches(s, "^(sk|pk|rk)-|^gh[pousr]_|^github_pat_|^xox[abp]-|^akia|^aiza|^eyj|-----begin")
    }

    /// Long digit runs and hex runs are numbers, accounts or digests.
    private static func opaque(_ value: String) -> Bool {
        let s = value.lowercased()
        return matches(s, "[0-9]{4,}") || matches(s, "[0-9a-f]{12,}")
    }

    /// The caller's application names: kept as given, one line, a few words.
    private static func appName(_ raw: String) -> String? {
        let parts = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        let name = parts.joined(separator: " ")
        guard lengths.contains(name.count), parts.count <= 5,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !parts.contains(where: sensitive) else { return nil }
        return name
    }

    /// Characters that hold a URL, a path, an address or a key together, so
    /// that one of those is judged whole and never mined for its pieces.
    private static func joins(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || ".+#/-_@:=~\\%&?$".contains(c))
    }

    private static func isCJK(_ c: Character) -> Bool {
        guard let value = c.unicodeScalars.first?.value else { return false }
        return (0x2E80...0x9FFF).contains(value) || (0xF900...0xFAFF).contains(value) ||
            (0xFF00...0xFFEF).contains(value) || (0x2014...0x2026).contains(value)
    }

    /// A capitalised word counts as a name only inside a Chinese sentence:
    /// in English prose every sentence starts with one.
    private static func embedded(_ chars: [Character], _ start: Int, _ end: Int) -> Bool {
        func skipped(_ c: Character) -> Bool { c.isWhitespace || "`'\"()[]".contains(c) }
        var i = start - 1
        while i >= 0, skipped(chars[i]) { i -= 1 }
        var j = end
        while j < chars.count, skipped(chars[j]) { j += 1 }
        let before: Character? = i >= 0 ? chars[i] : nil
        let after: Character? = j < chars.count ? chars[j] : nil
        guard before != nil || after != nil else { return false }
        return (before.map(isCJK) ?? true) && (after.map(isCJK) ?? true)
    }

    private static func labelled(_ chars: [Character], before start: Int) -> Bool {
        var lead = String(chars[max(0, start - 16)..<start]).lowercased()
        while let last = lead.last, last.isWhitespace || "：:是为=“\"'`「".contains(last) { lead.removeLast() }
        return labels.contains(where: lead.hasSuffix)
    }

    /// Single terms only, in the order they first appear. Sentences, code
    /// fragments and identifiers with underscores never match a shape.
    private static func terms(in text: String) -> [String] {
        let chars = Array(text.prefix(scanLimit + 1))
        let cut = chars.count > scanLimit
        var found = [String]()
        var i = 0
        while i < chars.count {
            guard joins(chars[i]) else { i += 1; continue }
            let start = i
            while i < chars.count, joins(chars[i]) { i += 1 }
            // A word the length limit cut in half is not the word that was written.
            if cut && i == chars.count { break }
            var core = String(chars[start..<i])
            while let last = core.last, ".:?".contains(last) { core.removeLast() }
            guard (2...termLimit).contains(core.count), !sensitive(core), !opaque(core),
                  !labelled(chars, before: start) else { continue }
            if let hit = term(core, embedded: embedded(chars, start, i)) { found.append(hit) }
        }
        return found
    }

    private static func term(_ core: String, embedded: Bool) -> String? {
        if let name = anyCase[core.lowercased()] { return name }
        if exactCase.contains(core) { return core }
        // C++, C#, Node.js, .NET, CI/CD.
        if matches(core, #"^[A-Z](\+\+|#)$"#) || matches(core, #"^[A-Z][A-Za-z0-9]{1,11}\.js$"#) ||
            core == ".NET" || matches(core, slashPair) { return core }
        guard core.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        // Abbreviations: API, JWT, EC2, HTTP2.
        if matches(core, "^[A-Z]{2,6}$") { return dullCapitals.contains(core) ? nil : core }
        if matches(core, "^[A-Z]{2,5}[0-9]{1,3}$") { return core }
        // A capital inside the word: SwiftUI, OAuth2, useEffect. Digits only
        // at the end, a real syllable, and no more than four parts, so that
        // random strings and long identifiers stay out.
        if matches(core, "^[A-Za-z]+[0-9]{0,2}$"), matches(core, "^.+[A-Z]"), matches(core, "[a-z]{2}") {
            let letters = Array(core)
            let turns = zip(letters, letters.dropFirst()).filter { $0.isLowercase && $1.isUppercase }.count
            return turns <= 3 ? core : nil
        }
        if embedded, matches(core, "^[A-Z][a-z]{2,11}$"), !dullWords.contains(core.lowercased()) { return core }
        return nil
    }
}
