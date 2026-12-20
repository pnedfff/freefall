import Foundation

/// A first reading of a sentence, before anything is sent anywhere: is it
/// ordinary talk, a clear request about the session list, or something that
/// looks like such a request with one part the recogniser did not get?
///
/// Only the last kind is held back. It stays on this Mac, may be heard a
/// second time with the public tool names as hints, and is then either
/// carried out, answered with a local question, or (when the second hearing
/// shows it was ordinary talk after all) passed on. A name that was not
/// understood is never replaced by a guess.
enum RouteSense: Equatable {
    enum Doubt: Equatable {
        /// The verb only sounds like "切到".
        case verb
        /// A name stands where a tool goes, and it is not a tool we know.
        case tool
        /// Two tools were named for one destination.
        case clash
    }
    case ordinary
    case command(RouteRequest)
    case unclear(Doubt, topic: String)

    static func judge(_ sentence: String, selecting: Bool, choosingTool: Bool = false) -> RouteSense {
        let request = RouteRequest.parse(sentence, selecting: selecting, choosingTool: choosingTool)
        // With two tools named, what was left over is no topic to rely on.
        if request.clash { return .unclear(.clash, topic: "") }
        // Inside a selection every word belongs to it; the router answers.
        if request.phrase != .none || selecting { return .command(request) }
        var k = TurnText.key(sentence)
        for lead in RoutePhrase.leads where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        guard (3...40).contains(k.count), !negated(k) else { return .ordinary }
        if let rest = afterNearMove(k) {
            // A verb that only sounds right needs a second sign of a session.
            if SessionTool.leading(in: rest) != nil {
                let mended = RouteRequest.parse("切到" + rest, selecting: false)
                if mended.clash { return .unclear(.clash, topic: "") }
                return mended.phrase == .none ? .ordinary : .command(mended)
            }
            if let found = slot(in: rest) { return .unclear(.tool, topic: found.rest) }
            let mended = RoutePhrase.parse("切到" + rest, selecting: false)
            if endsWithSession(rest) || mended.isMove { return .unclear(.verb, topic: rest) }
            return .ordinary
        }
        if let found = leadingSlot(k) { return .unclear(.tool, topic: found.rest) }
        return .ordinary
    }

    /// "切到主分支", "切换到虚拟环境": a verb of moving and a bare name,
    /// with no tool before it and no word for a session after it. That is
    /// also how one speaks of a branch, an environment or a theme, so on
    /// its own it is a request only when the name is a title that is there.
    /// The caller, which has the titles, decides; outside a selection a
    /// bare name that matches nothing is talk about code, and goes on as talk.
    static func bare(_ sentence: String) -> Bool {
        var k = TurnText.key(sentence)
        for lead in RoutePhrase.leads where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        guard let move = RoutePhrase.prefixes.first(where: k.hasPrefix) else { return false }
        let body = String(k.dropFirst(move.count))
        return SessionTool.leading(in: body) == nil && !endsWithSession(body)
            && !["那个", "那条"].contains(where: body.hasSuffix)
    }

    /// Whether a sentence turns a move down: "先别切到…", "取消", "算了".
    static func declines(_ sentence: String) -> Bool {
        var k = TurnText.key(sentence)
        for lead in RoutePhrase.leads where k.hasPrefix(lead) { k.removeFirst(lead.count) }
        return negated(k) || RoutePhrase.parse(sentence, selecting: true) == .cancel
    }

    /// "先别切到…": a refusal is talk, however much it sounds like a move.
    private static func negated(_ k: String) -> Bool {
        ["不要", "别", "先别", "先不", "不想", "不用", "不必", "甭"].contains(where: k.hasPrefix)
    }

    /// What follows two characters that sound like "切到" without being it
    /// ("七到", "青岛"). On their own they mean nothing: a place is a place.
    private static func afterNearMove(_ k: String) -> String? {
        guard k.count >= 4, !RoutePhrase.prefixes.contains(where: k.hasPrefix) else { return nil }
        let head = String(k.prefix(2))
        guard head.allSatisfy({ !$0.isASCII }) else { return nil }
        let said = EchoGuard.sounds(head)
        guard said.count == 2, said[1] == "dao", said[0].hasPrefix("q") else { return nil }
        return String(k.dropFirst(2))
    }

    private static func endsWithSession(_ k: String) -> Bool {
        if ["会话", "对话", "绘画"].contains(where: k.hasSuffix) { return true }
        return k.count >= 2 && EchoGuard.sounds(String(k.suffix(2))) == ["hui", "hua"]
    }

    /// "ATV的海港排班": a short name with Latin letters, before "的", that
    /// is no tool we know. It may be a tool that was misheard, or a word of
    /// the title; the caller that has the titles decides which.
    static func slot(in k: String) -> (name: String, rest: String)? {
        guard let cut = k.firstIndex(of: "的") else { return nil }
        var name = String(k[..<cut])
        let rest = String(k[k.index(after: cut)...])
        for tail in ["里面", "里边", "那边", "里"] where name.hasSuffix(tail) {
            name.removeLast(tail.count)
            break
        }
        guard (2...10).contains(name.count), rest.count >= 2,
              name.contains(where: { $0.isASCII && $0.isLetter }),
              SessionTool.leading(in: name) == nil else { return nil }
        return (name: name, rest: rest)
    }

    /// "cloud cold 刚才聊海港的那个会话": no verb, an unknown Latin name in
    /// front, and words that can only point at a session after it.
    private static func leadingSlot(_ k: String) -> (name: String, rest: String)? {
        let name = String(k.prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) }))
        guard (2...12).contains(name.count), name.contains(where: { $0.isLetter }),
              SessionTool.leading(in: k) == nil else { return nil }
        var rest = String(k.dropFirst(name.count))
        if let joint = ["里面的", "里边的", "那边的", "里的", "的"].first(where: rest.hasPrefix) { rest.removeFirst(joint.count) }
        let chatted = rest.range(of: #"^(?:刚才|刚刚|之前|上次|昨天|今天)?聊.+的那(?:个|条)$"#, options: .regularExpression) != nil
        guard rest.count >= 3, chatted || endsWithSession(rest) else { return nil }
        guard case .topic(let topic) = RoutePhrase.parse(rest, selecting: true) else { return nil }
        return (name: name, rest: topic)
    }
}
