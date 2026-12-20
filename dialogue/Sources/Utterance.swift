import Foundation

/// Keep one user turn, even when dictation reports several short finals.
/// Corrections update their own slice, never the next turn. No disk state.
struct SpokenThought {
    private var pieces = [(id:Int, words:String)]()
    mutating func append(_ text:String, id:Int, new:Bool) {
        if new {pieces.removeAll()}
        pieces.append((id,text))
        if pieces.count > 24 {pieces.removeFirst()}
    }
    mutating func revise(_ text:String, id:Int) {
        if let i = pieces.firstIndex(where:{$0.id == id}) {pieces[i].words = text}
    }
    var words: String {pieces.reduce("") {Self.join($0,$1.words)}}
    static func join(_ left:String,_ right:String) -> String {
        guard !left.isEmpty else {return right}
        guard !right.isEmpty else {return left}
        let leading = String(right.drop(while: { "，。、？！,.?! ".contains($0) }))
        let trimmed = String(left.reversed().drop(while: { "，。、,. ".contains($0) }).reversed())
        let hardBreak = left.last.map{"！？?!".contains($0)} ?? false
        if hardBreak || leading.isEmpty {return left+right}
        let overlap = min(trimmed.count,leading.count,9)
        if overlap>=2 {
            for n in stride(from:overlap,through:2,by:-1) where trimmed.suffix(n) == leading.prefix(n) {
                return trimmed + leading.dropFirst(n)
            }
        }
        let glue = trimmed.last?.isASCII == true && leading.first?.isASCII == true ? " " : ""
        let soft = trimmed.count <= 8 || leading.count <= 5 ||
            ["的","和","我觉得","你刚才","不用","可以","一起","就是","那个","这个","我希望","如果","然后","但是"].contains(where:trimmed.hasSuffix)
        return soft ? trimmed + glue + leading : left + glue + leading
    }
}
