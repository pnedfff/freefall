import Foundation

enum TurnText {
    static func key(_ value: String) -> String {
        let folded = value.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"zh-CN"))
        return pronouncedNumbers(folded).filter { $0.isLetter || $0.isNumber }
    }

    /// Clock, rate and decimal replies often come back as digits. Normalize
    /// only the comparison key; neither the user's transcript nor code changes.
    private static func pronouncedNumbers(_ text:String) -> String {
        guard text.contains(where:{$0.isASCII && $0.isNumber}) else {return text}
        let digits = Array("零一二三四五六七八九")
        func spell(_ raw:Substring)->String {
            String(raw.compactMap { $0.wholeNumberValue.map{digits[$0]} })
        }
        let pattern = try! NSRegularExpression(pattern:#"[0-9]+(?:\.[0-9]+)?"#)
        let f = NumberFormatter()
        f.locale=Locale(identifier:"zh_CN"); f.numberStyle = .spellOut
        let result = NSMutableString(string:text)
        for part in pattern.matches(in:text,range:NSRange(location:0,length:result.length)).reversed() {
            let token = result.substring(with:part.range)
            let pieces = token.split(separator:".")
            var words = spell(pieces[0])
            if pieces[0].count<=6, pieces[0].first != "0", let n=Int(pieces[0]) {
                words = f.string(from:NSNumber(value:n)) ?? words
            }
            if pieces.count>1 {words += "点"+spell(pieces[1])}
            result.replaceCharacters(in:part.range,with:words)
        }
        return (result as String).replacingOccurrences(of:"〇",with:"零")
    }
    static let terms = ["Finder","Downloads","Documents","Desktop","Applications","Pictures","Movies","Safari",
                        "Chrome","Codex","GitHub","Excel","Word","PowerPoint"]
    static func isSoundCheck(_ value:String) -> Bool {
        let k = key(value)
        return ["喂","喂喂","喂喂喂","哈喽","哈喽哈喽","hello","hellohello","小k小k",
                "小k小k在吗","听得见吗","听到了吗","能听见吗","听到我说话吗","能听清吗","能听见我说话吗"].contains(k)
    }
    static func isClosing(_ s: String) -> Bool {
        ["关闭麦克风","关掉麦克风","关麦","结束通话","结束对话","退出对话","停止聆听","停止试音","结束试音","停止监听"].contains(key(s))
    }
    static func isPause(_ s:String) -> Bool {
        ["静音","请静音","打开静音","开启静音","麦克风静音","暂停对话","先静音","先暂停对话","暂停监听","暂停聆听"].contains(key(s))
    }
    static func isCut(_ k: String) -> Bool {
        ["等一下","等等","停一下","先别说","打住","不对","我说的是","不是这个","先停一下","让我说","听我说"].contains(where:k.hasPrefix)
    }
    static func looksLikeEcho(_ words:String, of spoken:String) -> Bool {
        guard !spoken.isEmpty, !words.isEmpty else { return false }
        if spoken.contains(words) {return true}
        if words.count==2 && spoken=="请讲" {return syllables(words)==syllables(spoken)}
        guard words.count >= 3 else {return false}
        // The live recognizer often writes a homophone for an English name
        // coming from the speaker. Compare pronunciations, not Latin length.
        if distance(Array(words),in:Array(spoken)) <= words.count/3 { return true }
        let parts = syllables(words)
        guard parts.count >= 3 else {return false}
        let reference = syllables(spoken)
        return distance(parts,in:reference) <= (parts.count*2)/5
    }

    static func syllables(_ s:String) -> [String] {
        let spaced = s.replacingOccurrences(of:#"([a-zA-Z0-9]+)"#, with:" $1 ", options:.regularExpression)
        let romanized = (spaced.applyingTransform(.toLatin, reverse:false) ?? spaced)
            .folding(options:[.diacriticInsensitive,.caseInsensitive], locale:Locale(identifier:"zh_CN"))
        return romanized.split(whereSeparator:{ !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func distance<T:Equatable>(_ x:[T], in y:[T]) -> Int {
        var row = [Int](repeating:0,count:y.count+1)
        for a in x {
            var next = [row[0]+1]
            for (j,b) in y.enumerated() {
                next.append(min(next[j]+1,row[j+1]+1,row[j]+(a == b ? 0 : 1)))
            }
            row = next
        }
        return row.min() ?? Int.max
    }
}
