import Foundation

/// What the loudspeaker has just said, kept only long enough to tell its
/// echo from the user. Comparison keys only: no audio, nothing on disk, and
/// a line is dropped a few seconds after it was spoken.
struct EchoGuard {
    private struct Line {
        let key: String
        let sounds: [String]
        var until: Double
    }
    private var lines = [Line]()
    private var doubtAt: Double?

    /// Toneless syllables, with the initials and finals that speakers and
    /// recognisers both blur folded together. Latin words stay whole.
    static func sounds(_ text: String) -> [String] {
        TurnText.syllables(text).map { part in
            var s = part
            for (from, to) in [("zh", "z"), ("ch", "c"), ("sh", "s")] where s.hasPrefix(from) {
                s = to + String(s.dropFirst(2))
            }
            if s.count > 2, s.hasSuffix("ng") { s.removeLast() }
            return s
        }
    }

    /// Playback of `key` starts now and lasts until `ended`.
    mutating func began(_ key: String, now: Double) {
        lines.removeAll { $0.until < now }
        doubtAt = nil
        guard !key.isEmpty else { return }
        keep(Line(key: key, sounds: Self.sounds(key), until: .infinity))
    }

    /// Playback stopped. Its tail can still reach the recogniser for a moment.
    mutating func ended(now: Double, tail: Double) {
        for i in lines.indices where lines[i].until == .infinity { lines[i].until = now + tail }
        doubtAt = nil
    }

    /// A fixed cue of known length, such as the wake reply.
    mutating func note(_ key: String, until: Double) {
        guard !key.isEmpty else { return }
        keep(Line(key: key, sounds: Self.sounds(key), until: until))
    }

    mutating func clear() {
        lines.removeAll()
        doubtAt = nil
    }

    private mutating func keep(_ line: Line) {
        lines.append(line)
        if lines.count > 3 { lines.removeFirst() }
    }

    /// Whether `key` could be the loudspeaker heard back: the same words,
    /// the same sounds written differently (names, numbers, homophones), or
    /// close enough to them. `lenient` while playback is still running.
    func resembles(_ key: String, now: Double, lenient: Bool) -> Bool {
        let live = lines.filter { $0.until >= now }
        guard !key.isEmpty, !live.isEmpty else { return false }
        if live.contains(where: { $0.key.contains(key) }) { return true }
        let heard = Self.sounds(key)
        guard !heard.isEmpty else { return false }
        return live.contains { line in
            if heard.count <= 2 {
                // A word or two: only the very same sounds, in a row.
                return key.count >= 2 && Self.holds(line.sounds, heard)
            }
            let limit = lenient ? heard.count / 2 : heard.count * 2 / 5
            return Self.distance(heard, in: line.sounds) <= limit
        }
    }

    /// While the loudspeaker is on, one provisional result that disagrees
    /// with it is usually a mishearing. A cut word, a final result, or a
    /// second disagreeing result in a row is the user.
    mutating func barges(final: Bool, cut: Bool, now: Double) -> Bool {
        if final || cut {
            doubtAt = nil
            return true
        }
        if let first = doubtAt, now - first <= 3 {
            doubtAt = nil
            return true
        }
        doubtAt = now
        return false
    }

    /// An echo was recognised: an earlier doubt was the loudspeaker too.
    mutating func settled() { doubtAt = nil }

    private static func holds(_ long: [String], _ short: [String]) -> Bool {
        guard !short.isEmpty, long.count >= short.count else { return false }
        return (0...(long.count - short.count)).contains { start in
            Array(long[start..<start + short.count]) == short
        }
    }

    /// Edit distance from `x` to its best-matching stretch of `y`.
    private static func distance(_ x: [String], in y: [String]) -> Int {
        var row = [Int](repeating: 0, count: y.count + 1)
        for a in x {
            var next = [row[0] + 1]
            for (j, b) in y.enumerated() {
                next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (a == b ? 0 : 1)))
            }
            row = next
        }
        return row.min() ?? Int.max
    }
}
