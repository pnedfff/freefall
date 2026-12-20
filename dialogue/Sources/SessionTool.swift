import Foundation

/// The coding tool a session title belongs to. Titles arrive only through the
/// authorised catalogue: nothing here looks at a machine, a process or an API,
/// and a tool that is not in the catalogue is never guessed at.
enum SessionTool: String, CaseIterable, Codable, Equatable {
    case codex, agy, claude

    var label: String {
        switch self {
        case .codex: return "Codex"
        case .agy: return "AGY"
        case .claude: return "Claude Code"
        }
    }

    /// What a catalogue may call the tool. Anything else is refused.
    static func named(_ raw: String) -> SessionTool? {
        switch TurnText.key(raw) {
        case "codex": return .codex
        case "agy", "antigravity": return .agy
        case "claude", "claudecode": return .claude
        default: return nil
        }
    }

    /// How dictation writes the name: the letters, or Chinese that sounds
    /// like them. Chinese forms also match by sound, whatever was written.
    private var forms: [String] {
        switch self {
        case .codex: return ["codex", "codeex", "扣德克斯", "扣带克斯", "科德克斯", "考代克斯"]
        case .agy: return ["antigravity", "agy", "a吉歪", "诶吉歪", "艾吉歪", "安提格拉维提", "反重力"]
        // "cold" for "code" is the recogniser's usual slip on this one name.
        case .claude: return ["claudecode", "claudecold", "cloudcode", "cloudcold", "claude", "克劳德扣的", "克劳德", "克洛德", "克劳的"]
        }
    }

    /// The public names of the tools, as hot words for a second hearing.
    /// Session titles are never used for that.
    static let spokenNames = ["AGY", "Codex", "Claude Code", "Antigravity"]

    private static let table: [(tool: SessionTool, form: String, sounds: [String])] = {
        var rows = [(tool: SessionTool, form: String, sounds: [String])]()
        for tool in SessionTool.allCases {
            for form in tool.forms {
                let chinese = form.contains(where: { !$0.isASCII })
                rows.append((tool: tool, form: form, sounds: chinese ? EchoGuard.sounds(form) : []))
            }
        }
        // Longest first, so "Claude Code" is not read as "Claude" and a rest.
        return rows.sorted { $0.form.count > $1.form.count }
    }()

    private static func says(_ heard: String, _ row: (tool: SessionTool, form: String, sounds: [String])) -> Bool {
        if heard == row.form { return true }
        return !row.sounds.isEmpty && heard.contains(where: { !$0.isASCII }) && EchoGuard.sounds(heard) == row.sounds
    }

    /// A tool named at the very start of a `TurnText` key, and what follows
    /// it once a joining "的" or "里面" is dropped.
    static func leading(in key: String) -> (tool: SessionTool, rest: String)? {
        for row in table where key.count >= row.form.count {
            guard says(String(key.prefix(row.form.count)), row) else { continue }
            var rest = String(key.dropFirst(row.form.count))
            if rest == "里" {
                rest = ""
            } else if let joint = ["里面的", "里边的", "那边的", "里的", "的", "里面", "里边", "那边"].first(where: rest.hasPrefix) {
                rest.removeFirst(joint.count)
            }
            return (tool: row.tool, rest: rest)
        }
        return nil
    }

    /// A tool named anywhere in a short phrase. `loose` is for an answer
    /// inside the tool list only, where a bare "cloud" can mean Claude.
    static func anywhere(in key: String, loose: Bool = true) -> SessionTool? {
        for row in table where key.contains(row.form) { return row.tool }
        if loose, key.contains("cloud") { return .claude }
        let chars = Array(key)
        guard chars.count <= 24 else { return nil }
        for row in table where !row.sounds.isEmpty && chars.count >= row.form.count {
            for start in 0...(chars.count - row.form.count)
            where says(String(chars[start..<start + row.form.count]), row) {
                return row.tool
            }
        }
        return nil
    }
}

/// What a sentence asks of the session list, and the tool it names, if any.
/// The tool narrows first; the title is matched only inside it.
struct RouteRequest: Equatable {
    let phrase: RoutePhrase
    let tool: SessionTool?
    /// Two different tools were named for one destination. Neither is taken.
    let clash: Bool

    init(phrase: RoutePhrase, tool: SessionTool?, clash: Bool = false) {
        self.phrase = phrase
        self.tool = tool
        self.clash = clash
    }

    static func parse(_ sentence: String, selecting: Bool, choosingTool: Bool = false) -> RouteRequest {
        var k = TurnText.key(sentence)
        guard !k.isEmpty else { return RouteRequest(phrase: .none, tool: nil) }
        for lead in RoutePhrase.leads where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        // "帮我找 AGY 的…那个会话" names its tool after the verb as well.
        let move = RoutePhrase.verb(in: k)
        let body = move.map { String(k.dropFirst($0.count)) } ?? k
        if let named = SessionTool.leading(in: body) {
            // "换成" and "回到" also begin ordinary sentences; alone they prove nothing.
            let moving = selecting || (move != nil && move != "换成" && move != "回到")
            if named.rest.isEmpty {
                return moving ? RouteRequest(phrase: .list, tool: named.tool) : RouteRequest(phrase: .none, tool: nil)
            }
            let inner = RoutePhrase.parse(named.rest, selecting: true)
            guard inner != .none, moving || inner.isMove || RoutePhrase.pointsAtSession(named.rest) else {
                // "Codex 的回复太慢了" is about the tool, not a move to it.
                return RouteRequest(phrase: .none, tool: nil)
            }
            if let other = SessionTool.anywhere(in: named.rest, loose: false), other != named.tool {
                return RouteRequest(phrase: inner, tool: nil, clash: true)
            }
            return RouteRequest(phrase: inner, tool: named.tool)
        }
        if choosingTool, let tool = SessionTool.anywhere(in: k) { return RouteRequest(phrase: .list, tool: tool) }
        return RouteRequest(phrase: RoutePhrase.parse(sentence, selecting: selecting), tool: nil)
    }
}
