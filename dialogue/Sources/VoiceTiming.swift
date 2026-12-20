import Foundation

/// Durations come from the speech analyser, not the timestamps of data delivery.
/// Only timing and a local character count are retained for this speaking turn.
struct VoiceTiming {
    private var pieces:[(id:Int,start:Double,end:Double,count:Int,latin:Bool)] = []

    mutating func append(id:Int,start:Double,end:Double,words:String,newTurn:Bool) {
        if newTurn {pieces.removeAll(keepingCapacity:true)}
        guard start.isFinite && end.isFinite && start>=0 && end>start else {return}
        let normalized=TurnText.key(words)
        pieces.append((id,start,end,normalized.count,normalized.contains(where:{$0.isASCII && $0.isLetter})))
        if pieces.count>24 { pieces.removeFirst() }
    }

    mutating func revise(_ words:String,id:Int) {
        guard let i=pieces.firstIndex(where:{$0.id==id}) else {return}
        let normalized=TurnText.key(words)
        pieces[i].count=normalized.count
        pieces[i].latin=normalized.contains(where:{$0.isASCII && $0.isLetter})
    }

    var milliseconds:Int? {
        guard let a=pieces.first?.start,let b=pieces.last?.end,b>a else{return nil}
        return Int(((b-a)*1000).rounded())
    }
    var rate:String? {
        guard let duration=milliseconds,duration>=3000, !pieces.contains(where:{$0.latin}) else {return nil}
        let count=pieces.reduce(0) {$0+$1.count}
        guard count>=10 else {return nil}
        return String(format:"约 %.1f 字/秒",Double(count)*1000/Double(duration))
    }
}
