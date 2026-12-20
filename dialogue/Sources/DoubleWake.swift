import Foundation

/// One complete double call, or two adjacent final segments. Keep only the
/// first call's end time. Never promote a partial or an occurrence in prose.
struct DoubleWake {
    static let name = "小K小K"
    static let maxPause:Double = 2.5
    private var firstEnd: Double?
    private static let single = #"^\s*小\s*[kKＫｋ](?![A-Za-z0-9Ｋｋ])[\s，。！？、,.!?:：;；…—-]*"#

    private static func dropCall(_ s:String) -> String? {
        guard let range=s.range(of:single,options:.regularExpression) else {return nil}
        return String(s[range.upperBound...])
    }

    static func suffix(in text:String) -> String? {
        guard let afterFirst=dropCall(text) else {return nil}
        return dropCall(afterFirst)
    }

    mutating func consume(_ text:String,start:Double,end:Double,final:Bool)->String? {
        guard final else {return nil}
        let previous=firstEnd
        firstEnd=nil
        guard start.isFinite,end.isFinite,end>start,let rest=Self.dropCall(text) else {return nil}
        if let suffix=Self.dropCall(rest) {return suffix}
        if let previous, start >= previous - 0.06, start - previous <= Self.maxPause, end>previous {return rest}
        if rest.isEmpty {firstEnd=end}
        return nil
    }
}
