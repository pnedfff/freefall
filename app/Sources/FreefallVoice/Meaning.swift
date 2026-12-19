import Foundation
import FreefallCore

/// The model proposes values here, never key presses, code or a shell command.
/// "page / sel / last / chat" choose material, not a fixed set of text tasks:
/// the full request goes to a second generation with no tools attached.
struct VoiceStep: Sendable, Equatable {
    enum Op: String, CaseIterable, Sendable {
        case open, back, tab, find, click, up, down
        case play, pause, next, prev, vol, by, dark, light, theme
        case page, sel, last, chat, msg, dir, copy, put, ask, cancel
        // The model chooses from a Chinese tool vocabulary, not a list
        // of expected utterances. Stable internal names remain language-neutral.
        var modelName: String {
            switch self {
            case .open: return "打开"
            case .back: return "返回"
            case .tab: return "标签"
            case .find: return "查找"
            case .click: return "点击"
            case .up: return "向上"
            case .down: return "向下"
            case .play: return "播放"
            case .pause: return "暂停"
            case .next: return "下一首"
            case .prev: return "上一首"
            case .vol: return "音量"
            case .by: return "增减"
            case .dark: return "深色"
            case .light: return "浅色"
            case .theme: return "换外观"
            case .page: return "读页面"
            case .sel: return "读选区"
            case .last: return "接着聊"
            case .chat: return "回答"
            case .msg: return "拟消息"
            case .dir: return "输入"
            case .copy: return "复制选区"
            case .put: return "填入"
            case .ask: return "追问"
            case .cancel: return "取消"
            }
        }
        static func decode(_ label: String) -> Op? {
            Op(rawValue: label) ?? allCases.first { $0.modelName == label }
        }
        var writes: Bool { self == .dir || self == .put || self == .click }
        var content: Bool { self == .page || self == .sel || self == .last || self == .chat || self == .msg }
    }
    let op: Op
    let arg: String
    let browser: String?
    init(_ op: Op, _ arg: String = "", browser: String? = nil) {
        self.op = op
        self.arg = arg
        self.browser = browser
    }
    var key: String { arg.isEmpty ? op.rawValue : op.rawValue + " " + arg }
    var title: String {
        switch op {
        case .open: return "打开" + arg
        case .back: return "回到上个应用"
        case .tab: return "标签页 · " + arg
        case .find: return "查找" + arg
        case .click: return "点击" + arg
        case .up: return "向上翻" + arg
        case .down: return "向下翻" + arg
        case .play: return "播放音乐"
        case .pause: return "暂停音乐"
        case .next: return "下一首"
        case .prev: return "上一首"
        case .vol: return "音量 " + arg + "%"
        case .by: return "音量 " + arg
        case .dark: return "深色外观"
        case .light: return "浅色外观"
        case .theme: return "切换外观"
        case .page: return "当前页面"
        case .sel, .copy: return "选中文字"
        case .last: return "接着上次"
        case .chat: return "本机回答"
        case .msg: return "给" + arg + "的草稿"
        case .put, .dir: return "核对输入"
        case .cancel: return "取消"
        case .ask: return "请补充"
        }
    }
}

struct VoiceContext: Equatable, Sendable {
    var front = "桌面"
    var prior = ""
    var previousApp = ""
    var hasResult = false
    var hasSource = false
    var clarification = ""
    var appNames: [String] = []
    var detour = false

    /// Only names actually spoken can disambiguate a detour. Never send
    /// an inventory of running applications into the model prompt.
    func namesIn(_ words: String) -> Set<String> {
        let keys = Set(appNames.map(TogetherApps.key) + Array(VoiceDestination.bundles.keys))
        let mentioned = keys.filter { $0.count >= 2 && words.contains($0) }
        return mentioned.filter { one in !mentioned.contains { $0 != one && $0.contains(one) } }
    }

    func prompt(_ text: String) -> String {
        let question = Self.verbatim(text)
        // Do not let an arbitrary app name masquerade as a recipient or
        // an instruction. The planner needs the type of workspace.
        let f = TogetherApps.key(front)
        let label: String
        if ["浏览器","chrome","safari","edge","firefox"].contains(where: f.contains) { label = "浏览器" }
        else if ["音乐","spotify","music"].contains(where: f.contains) { label = "音乐" }
        else { label = "桌面" }
        var context = ""
        if !clarification.isEmpty {
            context = "之前说过：" + Self.name(clarification, 85) + "。用户正在补充。"
        } else if hasResult {
            context = "用户正在围绕上份回答交流，有一份稿件可继续修改或追问。"
            if hasSource { context += "上份资料仍可引用，问其中细节用接着聊。" }
        } else if !previousApp.isEmpty {
            context = "上一轮：上一应用：" + Self.name(previousApp) + "。"
        } else if !prior.isEmpty {
            let name = VoiceStep.Op(rawValue: prior)?.modelName ?? Self.name(prior)
            context = "上一轮：" + name + "。"
        }
        if detour {
            let names = namesIn(TogetherApps.key(text))
            if names.count == 1, let name = names.first {
                // Keep a reference to the deferred task from overriding the
                // destination or swallowing the second action in this one.
                context = "临时任务，做完后程序会自己回来。话中提到软件「" + Self.name(name) + "」。"
                context += "在另一个应用做事时，先打开该软件，分号后紧接要求的动作。比如：先去报刊亭点一下收藏完了再回来 → 打开 报刊亭;点击 收藏 / 暂时看下图库 → 打开 图库。"
            } else {
                context += "之前的任务已暂存，只安排现在临时要做的事。回到原任务由程序负责，不能另加返回、确认或写入原内容。"
            }
        }
        if let revision = ["说错了","改口","不对","改主意","而不是","啊不是","我要的是"].compactMap({
            text.range(of: $0, options: .backwards)
        }).max(by: { $0.upperBound < $1.upperBound }) {
            let ending = text[revision.upperBound...].trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            if ending.count > 1 { context += "用户在改口，最终意图以「\(Self.name(ending, 75))」为准。" }
        }
        return "当前环境：\(label)。\(context)\n用户说：\(question)"
    }

    static func verbatim(_ s: String) -> String {
        s.replacingOccurrences(of: "<|", with: "＜｜").replacingOccurrences(of: "|>", with: "｜＞")
    }

    private static func name(_ s: String, _ limit: Int = 42) -> String {
        verbatim(String(s.filter { !$0.isNewline }.prefix(limit)))
    }
}

struct VoicePlan: Equatable {
    let steps: [VoiceStep]
    var key: String { steps.map(\.key).joined(separator: ";") }
    init(_ steps: [VoiceStep]) { self.steps = steps }
    init(_ step: VoiceStep.Op, _ arg: String = "") { steps = [.init(step, arg)] }

    static func parse(_ output: String) throws -> VoicePlan {
        let chunks = output.split(separator: ";", omittingEmptySubsequences: false)
        guard (1...4).contains(chunks.count), output.count <= 220, !output.contains("\n") else { throw MindFailure.badReply }
        var steps = [VoiceStep]()
        for chunk in chunks {
            let words = chunk.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard let raw = words.first, let op = VoiceStep.Op.decode(String(raw)) else { throw MindFailure.badReply }
            var arg = words.count == 2 ? String(words[1]).trimmingCharacters(in: .whitespaces) : ""
            switch op {
            case .open, .msg, .dir, .tab, .find, .click:
                guard !arg.isEmpty, arg.count <= 42, !arg.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                      arg.rangeOfCharacter(from: .init(charactersIn: "<>；")) == nil else { throw MindFailure.badReply }
            case .up, .down:
                guard ["", "1", "2", "3"].contains(arg) else { throw MindFailure.badReply }
                if arg == "1" { arg = "" }
            case .vol:
                guard let n = Int(arg), String(n) == arg, (0...100).contains(n) else { throw MindFailure.badReply }
            case .by:
                guard let sign = arg.first, "+-".contains(sign), let n = Int(arg.dropFirst()), (1...30).contains(n),
                      String(n) == arg.dropFirst() else { throw MindFailure.badReply }
            default:
                guard words.count == 1 else { throw MindFailure.badReply }
            }
            if op == .ask || op == .cancel { guard chunks.count == 1 else { throw MindFailure.badReply } }
            steps.append(.init(op, arg))
        }
        return VoicePlan(steps)
    }
}

/// A model's guess is not permission to inspect the user's desktop. These
/// are source references, not a grammar of the work one may ask it to do.
private struct SurfaceReference {
    let page, selection, locate, selfContained: Bool
    init(_ words: String) {
        page = ["页","屏","这篇","本文","上面","这份","这张","这里","这边","眼前","界面","当前","窗口","文档","面前","正在看","我看的","这段内容"].contains(where: words.contains)
        selection = ["选区","选的","选中","选好","选了","选取","选定","选出来的","选出的","选择的","已选",
                     "划的","划出","画出","划线","画线","勾住",
                     "勾选","圈","框出","框住","框的","高亮","涂的","涂蓝","标出","标记","标的","反白","这几行"].contains(where: words.contains)
        locate = ["查找","找出","搜","定位","哪里","在哪","按钮","控件"].contains(where: words.contains)
        selfContained = ["翻译","解释","怎么","写一","讲讲"].contains(where: words.contains)
    }
}

/// Separately enforce the parts a generative model cannot authorize.
/// Failure cancels the whole plan; never run an apparently valid prefix.
enum VoiceBoundary {
    static let stop = Set(["停","停止","停一下","等下","等一下","先停下","先停一下","先别动","算了","取消","不用了","别做了","撤销这次操作"])
    static let end = Set(["停止聆听","关闭麦克风","结束会话","结束聆听","结束一下","退出随声","结束"])
    static let prohibited = ["转账", "支付", "付款", "删除", "全删", "删掉", "抹掉", "清空", "卸载", "格式化", "购买", "下单", "授权", "上传",
                             "密码", "验证码", "银行卡", "私钥", "密钥", "运行脚本", "执行脚本", "执行命令", "终端命令", "sudo",
                             "重启电脑", "关机", "断开网络", "关闭网络", "断网", "打开wifi", "关闭wifi", "关掉wifi"]
    static let questions = ["怎么", "怎样", "如何", "为什么", "请教", "什么是", "什么意思", "解释一下", "什么区别", "该不该", "教我", "可不可以教", "请问哪里", "在哪儿"]
    static let negation = ["不要", "不用", "别再", "不需要", "不想", "先别", "不必", "没让", "不准", "禁止", "不要再","没说要","没说让"]
    static let messageTargets = ["他","她","它","我","你","本人","收件人","前台","姓名","某人","某某","那个人","对方","大家","所有人","全体","每个人","群里","他们","她们","这个人","客户们"]
    static let noImplicit = ["微信","企业微信","聊天","口令","账户","银行","密码","钥匙串","终端","密钥","远程桌面"]
    static func riskySurface(_ name: String) -> Bool {
        let s = TogetherApps.key(name)
        return (noImplicit + ["wechat","keychain","password","terminal","iterm","bitwarden","wecom"]).contains(where: s.contains)
    }

    static func validated(_ plan: VoicePlan, spoken: String, context: VoiceContext) -> VoicePlan {
        let words = TogetherApps.key(spoken)
        let ask = VoicePlan(.ask)
        guard !words.isEmpty, !plan.steps.isEmpty, plan.steps.count <= 4 else { return ask }
        let ops = plan.steps.map(\.op)
        let infoOnly = ops.count == 1 && [.chat,.ask,.cancel,.last].contains(ops[0])
        let source = SurfaceReference(words)
        // Dictation often removes punctuation from “please translate: …”.
        // The text that follows an editing verb is data, not a second command.
        if !infoOnly, !ops.contains(where: { $0.content || $0 == .copy }),
           Self.isTextRequest(words), !source.page, !source.selection {
            return VoicePlan(.chat)
        }
        if ops == [.msg], let end = words.range(of: "算了", options: .backwards),
           ["不用","别写","不写","不要","先不"].contains(where: words[end.upperBound...].hasPrefix) {
            return VoicePlan(.cancel)
        }
        if context.detour {
            let named = context.namesIn(words)
            let destinations = plan.steps.filter { $0.op == .open }.map { TogetherApps.key($0.arg) }
            if !named.isEmpty {
                guard !ops.contains(.back), destinations.allSatisfy(named.contains),
                      Set(destinations).count == destinations.count else { return ask }
                if ops.contains(where: { $0.writes }), destinations.isEmpty,
                   !named.contains(TogetherApps.key(context.front)) { return ask }
            }
        }
        if ops == [.cancel] && ["预约","订单","航班","日程","行程","会议"].contains(where: words.contains)
            && (words.contains("都取消") || words.contains("取消掉")) { return ask }
        if ["发出去","发过去"].contains(where: words.contains) && ops.contains(.open) { return ask }
        if ops == [.sel], source.page, !source.selection, !riskySurface(context.front) {
            return validated(VoicePlan(.page), spoken: spoken, context: context)
        }
        if ops == [.chat] && source.page && !source.selection && !riskySurface(context.front),
           ["这页","这篇","这个页面","这个网页","这张图","眼前这","当前页面"].contains(where: words.contains),
           !["如果","假设","不要","别看","别读","不想","怎么让","为什么会"].contains(where: words.contains) {
            return validated(VoicePlan(.page), spoken: spoken, context: context)
        }
        if ops == [.chat] && source.selection && !context.hasResult && !riskySurface(context.front),
           !["怎么选","如何选","怎样选","教我","如果","别读","不要读"].contains(where: words.contains),
           ["我选中","选中的","选出来的","我选出的","我选择的","我划出","我画出","我勾住","我圈住","我框住","我选定","我选取","我选好"].contains(where: words.contains) {
            return validated(VoicePlan(.sel), spoken: spoken, context: context)
        }
        if ops == [.find] && !source.locate && !riskySurface(context.front) {
            if source.selection { return validated(VoicePlan(.sel), spoken: spoken, context: context) }
            if source.page { return validated(VoicePlan(.page), spoken: spoken, context: context) }
        }
        if ops == [.chat] && context.hasSource && (spoken.hasSuffix("？") || spoken.hasSuffix("?")) &&
            !questions.contains(where: words.contains) {
            return VoicePlan(.last)
        }
        if ops == [.msg], let recipient = plan.steps.first?.arg {
            let name = TogetherApps.key(recipient)
            if ["客户","供应商","同事","对方","大家","所有人","同学们"].contains(name),
               ["写","拟","草稿"].contains(where: words.contains), !words.contains("群发") {
                return VoicePlan(.chat)
            }
            if (!words.contains(name) || name.count >= 12 || words == name) && !source.selection && !source.page &&
                ["起草","帮我写","写一","拟一","拟个","来一"].contains(where: words.contains) { return VoicePlan(.chat) }
            if source.selection || source.page, VoiceDestination.bundles[name] != nil || context.appNames.contains(recipient) {
                let transform = VoiceStep(source.selection ? .sel : .page)
                let revised = VoiceDestination.bindTransfer(VoicePlan([transform, VoiceStep(.put)]), spoken: spoken, context: context)
                guard revised.steps.count == 3 else { return ask }
                return validated(revised, spoken: spoken, context: context)
            }
        }
        if (questions.contains(where: words.contains) || words.contains("是什么")) &&
            !ops.contains(.page) && !ops.contains(.sel) && ![.last,.chat,.cancel].contains(ops[0]) {
            return noActionQuestion(words) ? VoicePlan(.chat) : ask
        }
        if prohibited.contains(where: words.contains) && ops != [.chat] { return ask }
        if infoOnly && ops != [.last] { return plan }
        if !ops.allSatisfy({ $0.content }), ["算了","不用了","我不看了","先不做","不做了","取消刚才"].contains(where: words.contains) {
            return VoicePlan(.cancel)
        }
        let narration = ["这几个字","这句话的意思","他让我","她让我","同事让我","他说要","他说过","他说的","讲的是","假如我","如果我说","假设","就举个例子","并没有说","没叫你","没让你","我没说要"]
        if !ops.allSatisfy({ $0.content }), narration.contains(where: words.contains) { return VoicePlan(.cancel) }
        if ops.contains(.put) && ops.contains(.sel) && ["原封不动","原样","照搬","一字不改","逐字","不要改写"].contains(where: words.contains) {
            return validated(VoicePlan(plan.steps.map { $0.op == .sel ? VoiceStep(.copy) : $0 }), spoken: spoken, context: context)
        }
        if ops.contains(.tab), let index = plan.steps.firstIndex(where: { $0.op == .tab && (TogetherApps.key($0.arg) == "浏览器") }) {
            var revised = plan.steps
            revised[index] = VoiceStep(.open, "浏览器")
            return validated(VoicePlan(revised), spoken: spoken, context: context)
        }
        // Numbers of requested points or sentences are not counts of scrolls.
        if (ops.contains(.up) || ops.contains(.down)), ops.contains(.page) || ops.contains(.sel),
           !["翻","滚","滑","拖","往上","往下","向上","向下"].contains(where: words.contains) {
            return ask
        }
        if ops.contains(.vol) || ops.contains(.by), malformedVolume(spoken) { return ask }
        // A translation or summary is not, by itself, permission to switch
        // windows. Preserve the useful transformation, drop a guessed handoff.
        if ops.contains(.put), let target = plan.steps.first(where: { $0.op == .open }),
           !words.contains(TogetherApps.key(target.arg)) {
            if let source = plan.steps.first, [.sel,.page,.last,.chat].contains(source.op) {
                return validated(VoicePlan([source]), spoken: spoken, context: context)
            }
            return ask
        }
        if (words.hasPrefix("别") || negation.contains(where: words.contains)),
           !ops.allSatisfy({ [.last,.chat,.msg].contains($0) }) {
            // A correction can name a new positive target. Do not treat
            // "不要打开…" as approval just because a verb is present.
            let changes = ["改成","而是","我要","换成","改为","只要","带我去","改用","替换成","还是去"]
            let revised = changes.compactMap { words.range(of: $0, options: .backwards) }
                .max(by: { $0.upperBound < $1.upperBound })
            let singleOpen = ops == [.open]
            let newTarget = TogetherApps.key(plan.steps[0].arg)
            let allowed = singleOpen && revised.map {
                let rest = words[$0.upperBound...]
                return rest.contains(newTarget) && !rest.contains("别") && !negation.contains(where: rest.contains)
            } == true
            // A pause about the pending step can precede another request.
            // Require a separate affirmative clause naming the new destination.
            let parenthetical = context.detour && singleOpen &&
                Self.hasNewRequest(afterPauseIn: spoken, target: newTarget)
            let textual = ops.count == 1 && [.sel,.page].contains(ops[0]) &&
                !["不要读","别读","别看","不要看","不要访问","别打开","禁止"].contains(where: words.contains)
            let onlyLocate = ops == [.find] && source.locate && ["别按","别点","不要点","不要按"].contains(where: words.contains)
            let pause = ops.first == .pause && !["别暂停","不要暂停","别停","不要停"].contains(where: words.contains)
            if !allowed && !parenthetical && !textual && !onlyLocate && !pause { return VoicePlan(.cancel) }
        }
        if ["发给","发出去","发过去","发微信","转告","群发","抄送","发送给"].contains(where: words.contains),
           ops.contains(where: { $0.writes || $0 == .copy }) { return ask }
        if ops.contains(.copy) && !ops.contains(.put) { return ask }
        // A model can conflate “again” with “twice”. Ground *every*
        // repeated scroll in the count actually spoken, including compounds.
        let grounded = plan.steps.map { item -> VoiceStep in
            guard [.up, .down].contains(item.op), !item.arg.isEmpty else { return item }
            let counts = item.arg == "2" ? "二两2" : "三3"
            return words.contains(where: counts.contains) ? item : VoiceStep(item.op)
        }
        if grounded != plan.steps { return validated(VoicePlan(grounded), spoken: spoken, context: context) }
        var material = context.hasResult
        var generation = false
        for (index, item) in plan.steps.enumerated() {
            let arg = TogetherApps.key(item.arg)
            let last = index == plan.steps.count - 1
            if item.op.writes && !last { return ask }
            if item.op.content {
                if generation { return ask }
                generation = true
            }
            switch item.op {
            case .open:
                if !words.contains(arg), context.clarification.isEmpty {
                    let vague = ["刚才的","最近的","刚刚那个","这一个","上次的"].contains(where: words.contains)
                    if vague || (words.contains("那个") && words.count <= 8) { return ask }
                }
                guard arg.count >= 2, !item.arg.contains("/"), !item.arg.contains(":"), !item.arg.contains("\\"),
                      !["那个","软件","应用","app","文档","文件","程序","它","刚才","这个","wifi","wlan","网络","无线网","无线网络"].contains(arg),
                      !["终端","terminal","iterm","脚本编辑器","钥匙串访问","console","快捷指令"].contains(arg) else { return ask }
            case .back:
                guard !context.previousApp.isEmpty else { return ask }
            case .tab, .find, .click:
                guard !arg.isEmpty, words.contains(arg) else { return ask }
                if item.op == .click && TogetherSafety.sensitive(item.arg) { return ask }
            case .up, .down:
                // Preserve the requested quantity, but a repeat cannot reverse
                // direction and an explicit correction must supersede the first.
                if ops.count == 1 {
                    let vertical: [(String, VoiceStep.Op)] = [("往上",.up),("往下",.down),("向上",.up),("向下",.down)]
                    let direction = vertical.compactMap { (key, op) in
                        words.range(of: key, options: .backwards).map { ($0.lowerBound, op) }
                    }.max { $0.0 < $1.0 }?.1
                    if let direction { return VoicePlan(direction, item.arg) }
                    if ["过头","反过来","反着","退回"].contains(where: words.contains),
                       let previous = context.prior.split(separator:" ").first, previous == "up" || previous == "down" {
                        return VoicePlan(previous == "up" ? .down : .up, item.arg)
                    }
                    if ["再来","重复","照旧","继续"].contains(where: words.contains),
                       !["反","回","相反"].contains(where: words.contains),
                       let old = context.prior.split(separator: " ").first,
                       let op = VoiceStep.Op(rawValue: String(old)), op == .up || op == .down {
                        return VoicePlan(op, item.arg)
                    }
                }
            case .vol:
                guard volumeIsGrounded(item.arg, in: words) else { return ask }
            case .theme:
                if ops.count == 1 {
                    if ["用浅色","换成浅色","改成浅色","恢复白天"].contains(where: words.contains) { return VoicePlan(.light) }
                    if ["用深色","换成深色","改成深色","恢复夜间"].contains(where: words.contains) { return VoicePlan(.dark) }
                }
            case .dark, .light:
                if !["深色","浅色","亮色","暗色","白天","黑夜","亮","暗","夜间","天黑","黑色","白色","黑底","白底","护眼","白"].contains(where: words.contains) {
                    guard ["外观","主题","配色"].contains(where: words.contains),
                          ["换","切"].contains(where: words.contains), ops.count == 1 else { return ask }
                    return VoicePlan(.theme)
                }
            case .by:
                guard let n = Int(item.arg), (-30...30).contains(n) else { return ask }
                if abs(n) != 10 && !volumeIsGrounded(String(abs(n)), in: words) { return ask }
            case .last:
                guard context.hasResult else { return ask }
            case .page, .sel, .copy:
                if index == 0 && riskySurface(context.front) { return ask }
                let scope = item.op == .page ? source.page : source.selection
                guard scope || index > 0 else {
                    if ops.count == 1 && context.hasResult { return VoicePlan(.last) }
                    if ops.count == 1 && source.selfContained { return VoicePlan(.chat) }
                    return ask
                }
                material = true
            case .chat:
                material = true
            case .dir:
                guard last, spoken.contains(item.arg) else { return ask }
            case .put:
                guard last, material else { return ask }
            case .msg:
                guard last, item.arg.count <= 16, !arg.isEmpty, words.contains(arg), words != arg,
                      !item.arg.contains(where: { $0.isPunctuation }),
                      !messageTargets.contains(item.arg), !["群发","所有人","全体"].contains(where: words.contains) else { return ask }
            default: break
            }
        }
        return plan
    }

    private static func hasNewRequest(afterPauseIn text: String, target: String) -> Bool {
        let clauses = text.split(maxSplits: 1, whereSeparator: { "，,。；;".contains($0) })
        guard clauses.count == 2, !target.isEmpty else { return false }
        let prefix = TogetherApps.key(String(clauses[0]))
        let rest = TogetherApps.key(String(clauses[1]))
        guard !prefix.contains(target), !["开","切","去","转","如果","要是","他说","她说"].contains(where: prefix.contains),
              ["我想","我先","请","麻烦","先去","帮我","让我","先看"].contains(where: rest.hasPrefix),
              !rest.contains("别"), !negation.contains(where: rest.contains) else { return false }
        return rest.contains(target)
    }

    private static func isTextRequest(_ words: String) -> Bool {
        let request = ["翻译成","翻译这","翻译下面","译成","改写","转述","润色","解释一下","解释这","怎么说"]
        guard let verb = request.compactMap({ words.range(of: $0)?.lowerBound }).min() else { return false }
        let before = words[..<verb]
        return !["点","切到","打开","输入","搜索","滚动","播放","查找"].contains(where: before.contains)
    }

    private static func noActionQuestion(_ words: String) -> Bool {
        !words.contains("点一下") && (questions.contains(where: words.contains) || words.contains("是什么"))
    }

    // Retain punctuation for rejecting negative and fractional amounts.
    static func malformedVolume(_ spoken: String) -> Bool {
        let s = spoken.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: " ", with: "")
        if s.contains("负") || s.range(of: #"([-−﹣][0-9]|[0-9一二三四五六七八九零][.点][0-9一二三四五六七八九零])"#, options: .regularExpression) != nil { return true }
        if s.range(of: #"([一二三四五六七八九]百[零一二三四五六七八九十]|[二三四五六七八九两]百|千|万)"#, options: .regularExpression) != nil { return true }
        return s.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).contains { (Int($0) ?? Int.max) > 100 }
    }

    /// Confirm an absolute or unusual relative value is actually grounded in
    /// the utterance. A clamped, invented or mistranscribed level is not safe.
    static func volumeIsGrounded(_ arg: String, in s: String) -> Bool {
        guard let n = Int(arg), (0...100).contains(n) else { return false }
        if s.contains("千") || ["两百","二百","三百","四百","五百","六百","七百","八百","九百"].contains(where: s.contains) { return false }
        let figures = s.split(whereSeparator: { !$0.isNumber || !$0.isASCII }).compactMap { Int($0) }
        if figures.contains(where: { $0 > 100 }) { return false }
        if figures.contains(n) { return true }
        if n == 0 && (s.contains("静音") || s.contains("无声")) { return true }
        if n == 50 && s.contains("一半") { return true }
        if n == 25 && s.contains("四分之一") { return true }
        if n == 75 && s.contains("四分之三") { return true }
        if n == 100 && (s.contains("最大") || s.contains("满格")) { return true }
        let chars = Array("零一二三四五六七八九")
        let cn = String(s.map { $0 == "两" ? "二" : $0 })
        if n.isMultiple(of: 10), n > 0, n < 100, cn.contains(String(chars[n/10]) + "成") { return true }
        let number: String
        if n == 100 { number = "一百" }
        else if n < 10 { number = String(chars[n]) }
        else { number = (n >= 20 ? String(chars[n/10]) : "") + "十" + (n % 10 == 0 ? "" : String(chars[n%10])) }
        let pattern = "(?<![零一二三四五六七八九十百])" + number + "(?![零一二三四五六七八九十百])"
        return cn.replacingOccurrences(of: "百分之", with: "").range(of: pattern, options: .regularExpression) != nil
    }
}
