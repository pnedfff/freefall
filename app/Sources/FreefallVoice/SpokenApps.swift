import Foundation
import FreefallCore

/// Constrain ambiguous speech to an entity the user can already see in the
/// app switcher. Only an app name can be repaired. Message and dictation
/// contents, tool arguments and the raw transcript always stay as spoken.
struct SpokenApps {
    private var names = [String]()
    private var sounds = [String: [String]]()

    init(_ running: [String] = []) {
        for name in Set(running) {
            let key = TogetherApps.key(name)
            guard (2...36).contains(key.count), !VoiceBoundary.riskySurface(name) else { continue }
            names.append(name)
            if let pronunciation = Self.sound(key) { sounds[pronunciation, default: []].append(name) }
        }
    }

    private static func sound(_ word: String) -> String? {
        guard (4...12).contains(word.count),
              word.unicodeScalars.allSatisfy({ (0x4e00...0x9fff).contains($0.value) }),
              let pinyin = word.applyingTransform(.mandarinToLatin, reverse: false) else { return nil }
        return pinyin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "zh_CN"))
    }

    private func candidates(_ key: String) -> [String] {
        let literal = names.filter { TogetherApps.key($0) == key }
        if !literal.isEmpty { return literal }
        guard let sound = Self.sound(key), let matched = sounds[sound] else { return [] }
        return matched.filter { name in
            let other = TogetherApps.key(name)
            return other.count == key.count && zip(key, other).filter { $0 == $1 }.count >= 2
        }
    }

    func resolve(_ proposed: VoicePlan, transcript: String) -> VoicePlan {
        guard let last = proposed.steps.last else { return proposed }
        let words = TogetherApps.key(transcript)
        // A corrected destination replaces the suggested detour. Never
        // execute an intermediate app switch invented by the model.
        let switchOnly = proposed.steps.count == 1 || proposed.steps.map(\.op) == [.back,.open]
        guard switchOnly, last.op == .open || last.op == .back || last.op == .tab else { return proposed }
        if last.op == .tab && ["标签","网页","页面","浏览器","网站"].contains(where: words.contains) { return proposed }
        let literal = names.filter { words.hasSuffix(TogetherApps.key($0)) }
        if let whole = literal.max(by: { $0.count < $1.count }) {
            return VoicePlan(.open, whole)
        }
        if last.op == .back {
            // “回到刚才那个应用” really means back. “切回 <name>” means
            // the named one, not just whatever happened to be last.
            let lengths = Set(names.map { TogetherApps.key($0).count })
            for size in lengths.sorted(by: >) where words.count > size {
                let matches = candidates(String(words.suffix(size)))
                if matches.count == 1 { return VoicePlan(.open, matches[0]) }
                if matches.count > 1 { return VoicePlan(.ask) }
            }
            // Never treat an unrecognized named destination as "previous".
            let relative = ["刚才","刚刚","之前","上一","上个","原来","先前","那个","前一","前面","去过","方才","切回去","返回去"]
            if words.count > 4 && !relative.contains(where: words.contains) { return VoicePlan(.ask) }
            return proposed
        }
        let key = TogetherApps.key(last.arg)
        guard !key.isEmpty, words.contains(key) else { return switchOnly && proposed.steps.count > 1 ? VoicePlan(.ask) : proposed }
        let matches = candidates(key)
        if matches.count == 1 { return VoicePlan(.open, matches[0]) }
        if matches.count > 1 { return VoicePlan(.ask) }
        return last.op == .open ? VoicePlan([last]) : proposed
    }
}

struct VoiceDestination {
    static let bundles: [String: [String]] = [
        "浏览器": ["com.google.Chrome", "com.apple.Safari"],
        "谷歌浏览器": ["com.google.Chrome"], "chrome": ["com.google.Chrome"],
        "safari": ["com.apple.Safari"], "备忘录": ["com.apple.Notes"], "便笺": ["com.apple.Stickies"],
        "日历": ["com.apple.iCal"], "音乐": ["com.apple.Music"], "网易云音乐": ["com.netease.163music"],
        "网易云": ["com.netease.163music"], "微信": ["com.tencent.xinWeChat"], "企业微信": ["com.tencent.WeWorkMac"],
        "邮件": ["com.apple.mail"], "计算器": ["com.apple.calculator"], "提醒事项": ["com.apple.reminders"],
        "地图": ["com.apple.Maps"], "文本编辑": ["com.apple.TextEdit"], "访达": ["com.apple.finder"],
        "预览": ["com.apple.Preview"], "照片": ["com.apple.Photos"], "时钟": ["com.apple.clock"],
        "系统设置": ["com.apple.systempreferences"], "keynote": ["com.apple.iWork.Keynote"],
        "pages": ["com.apple.iWork.Pages"], "numbers": ["com.apple.iWork.Numbers"],
        "agy": ["com.google.antigravity"], "antigravity": ["com.google.antigravity"],
        "word": ["com.microsoft.Word"], "excel": ["com.microsoft.Excel"], "ppt": ["com.microsoft.Powerpoint"]
    ]
    /// Keep source, destination and write intent separate. When Qwen says
    /// only "open" or only "put" for an explicit transfer, bind all three
    /// before the first operation. A content source comes before the switch.
    static func bindTransfer(_ plan: VoicePlan, spoken: String, context: VoiceContext) -> VoicePlan {
        let phrase = TogetherApps.key(spoken)
        let ops = plan.steps.map(\.op)
        guard !ops.isEmpty, !ops.contains(.cancel), !ops.contains(.ask) else { return plan }
        let candidates = Set(context.appNames + Array(bundles.keys))
        let cues = ["写进","写到","放到","填到","填进","贴到","放进","写入","填入","复制到","记到","抄到","放入","存进","录入","加到","放在","写在","搬到","带去","挪到"]
        guard let end = cues.compactMap({ phrase.range(of: $0, options: .backwards) }).max(by: { $0.lowerBound < $1.lowerBound })
        else {
            // An explicit full app name wins over a generic category.
            if ops == [.open], let name = longestName(ending: phrase, among: candidates),
               !phrase.contains("不要"), !phrase.contains("别") {
                return VoicePlan(.open, name)
            }
            return plan
        }
        let before = String(phrase[..<end.lowerBound])
        if ["不要","不用","先别","别"].contains(where: before.hasSuffix) && !ops.contains(.put) { return plan }
        let suffix = String(phrase[end.upperBound...])
        guard !suffix.isEmpty, !["这里","光标","当前","这个","这一","输入框","里面","此处","下方","那里"].contains(where: suffix.hasPrefix)
        else { return plan }
        guard ops.last == .put || ops.contains(.open) || ops.contains(.last) || ops.contains(.page) || ops.contains(.sel) else { return plan }
        let named = candidates.filter { suffix.hasPrefix(TogetherApps.key($0)) && !TogetherApps.key($0).isEmpty }
        let opens = plan.steps.filter { $0.op == .open }
        let modelName = opens.last?.arg
        let matchesModel = modelName.map { suffix.contains(TogetherApps.key($0)) } ?? false
        let resolved = named.max(by: { $0.count < $1.count }) ?? (matchesModel ? modelName : nil)
        // “把会面地点挪到码头” revises content. An unrecognised
        // destination can never turn a text-only request into a handoff.
        guard let target = resolved, !ops.contains(.back) else {
            if ops.count == 1, [.last, .sel, .page].contains(ops[0]) { return plan }
            return VoicePlan(.ask)
        }
        if let modelName, TogetherApps.key(modelName) != TogetherApps.key(target) { return VoicePlan(.ask) }
        guard opens.count <= 1, !before.contains(TogetherApps.key(target)) else { return plan }
        var input = plan.steps.filter { $0.op != .open && $0.op != .put }
        if (input.isEmpty || input.first?.op == .sel),
           ["选好","选中","选区","圈出","标出","勾住"].contains(where: before.contains),
           ["原样","原文","原封不动","一字不改","别动","逐字"].contains(where: before.contains) {
            input = [VoiceStep(.copy)]
        }
        guard input.count <= 1, input.allSatisfy({ [.sel,.page,.last,.copy,.chat].contains($0.op) }) else {
            return VoicePlan(.ask)
        }
        let existing = context.hasResult && ["版","这段","这份","这个","刚才","上次","上面","结果","原样","它"].contains(where: before.contains)
        if input.isEmpty && !existing && !ops.contains(.put) { return VoicePlan(.ask) }
        var steps = input
        if existing && input.first?.op == .last && !ops.contains(.put) { steps.removeAll() }
        if TogetherApps.key(target) != TogetherApps.key(context.front) || modelName != nil { steps.append(VoiceStep(.open, target)) }
        steps.append(VoiceStep(.put))
        return VoicePlan(steps)
    }

    private static func longestName(ending phrase: String, among names: Set<String>) -> String? {
        names.filter { name in
            let key = TogetherApps.key(name)
            return key.count >= 2 && phrase.hasSuffix(key)
        }.max(by: { $0.count < $1.count })
    }

    static let players = Set(["com.apple.music", "com.spotify.client", "com.netease.163music"])

    static func music(_ app: TogetherApp?) -> Bool {
        guard let app else { return false }
        return players.contains((app.bundleID ?? "").lowercased()) || ["网易云音乐", "音乐", "Spotify"].contains(app.name)
    }

    static func exact(_ spoken: String, in running: [TogetherApp], front: TogetherApp?) throws -> TogetherApp? {
        let key = TogetherApps.key(spoken)
        guard !key.isEmpty else { return nil }
        let ids = Set((bundles[key] ?? []).map { $0.lowercased() })
        if key == "浏览器", case .one(let browser) = TogetherApps.browser(running: running, front: front) { return browser }
        let found = running.filter { app in
            ids.contains((app.bundleID ?? "").lowercased()) || TogetherApps.names(app).contains(key)
        }
        if found.count > 1 { throw MindFailure.message("同时找到多个「\(spoken)」，请说应用全名。") }
        return found.first
    }
}
