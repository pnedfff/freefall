import Foundation

/// A conversational question, never authorization to run an action. The reply
/// still travels to the same paired conversation with its exact wording.
struct SpokenQuestion {
    let line:Int
    let words:String
    let options:[String]

    init?(line:Int,words:String,encoded:String?) {
        guard let encoded,let choices=try? JSONDecoder().decode([String].self,from:Data(encoded.utf8)),
              (2...3).contains(choices.count),Set(choices.map(TurnText.key)).count==choices.count,
              choices.allSatisfy({ item in
                  (1...30).contains(item.count) && !TurnText.key(item).isEmpty &&
                  !item.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains)
              }) else {return nil}
        self.line=line
        self.words=words
        self.options=choices
        guard narration.count<=210 else {return nil}
    }
    var narration:String {
        let list=zip(["一","二","三"],options).map{$0+"，"+$1}.joined(separator:"。")
        return words+" "+list+"。说序号，也可以直接说你的想法。"
    }
    enum Choice:Equatable {case answer(Int), repeatList, other, missing}
    func resolve(_ words:String)->Choice {
        let key=TurnText.key(words)
        if ["前者","后者"].contains(key) && options.count != 2 {return .missing}
        if let i=options.firstIndex(where:{TurnText.key($0)==key}) {return .answer(i)}
        switch RoutePhrase.parse(words,selecting:true) {
        case .ordinal(let index):
            return options.indices.contains(index-1) ? .answer(index-1):.missing
        case .again:return .repeatList
        case .last:return .answer(options.count-1)
        default:return .other
        }
    }
}
