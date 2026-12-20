import Foundation

/// The router only chooses an address. It has no transport. In a read-only
/// directory, even a "confirm" cannot submit a message or claim a transfer.
///
/// Sessions of several tools share one directory, in the order it was given.
/// A tool that is named narrows the search first; a title is then matched
/// only inside it. A tool that is not open is said so, a tool that was not
/// understood is asked for, and a title that several tools have is listed:
/// in none of these cases is a destination proposed in another tool.
struct CallRouter {
    enum Stage:String {case idle, picking, proposed, held, tools}
    enum Effect:Equatable {case pass, local, request(String)}
    /// Whether this call may read a tool's sessions at all.
    enum Access:String {case ready, denied, offline}
    private struct Step {
        let stage:Stage
        let candidates:[CallAddress]
        let scope:SessionTool?
        let wanted:String
        let message:String
    }
    private(set) var directory:[CallAddress] = []
    private(set) var currentKey = ""
    private(set) var previousKey:String?
    private(set) var candidates:[CallAddress] = []
    private(set) var stage:Stage = .idle
    private(set) var message = ""
    private(set) var limited = false
    private(set) var ticket = 0
    private(set) var handoffPending = false
    /// The tool a selection is confined to, until it is cancelled.
    private(set) var scope:SessionTool?
    /// The topic that waits for a tool to be chosen: "…的海港排班".
    private(set) var wanted = ""
    private(set) var access:[SessionTool:Access] = [:]
    private var trail:[Step] = []
    private var rewound = false
    private static let numbers = ["一","二","三"]

    var holding:Bool {stage != .idle}
    var current:CallAddress? {directory.first{$0.key==currentKey}}
    var currentID:String {current?.id ?? ""}
    /// The tool of the session the call is paired with.
    var home:SessionTool {current?.tool ?? .codex}
    var mixed:Bool {Set(directory.map(\.tool)).count > 1}
    /// Whether an entry needs its tool said or shown next to it.
    var tagged:Bool {mixed && scope == nil}
    var destination:CallAddress? {stage == .proposed || stage == .held ? candidates.first : nil}
    var position:Int? {directory.firstIndex(where:{$0.key==currentKey})}
    private var lane:[CallAddress] {scope.map { tool in directory.filter{$0.tool==tool} } ?? directory}
    var label:String {
        switch stage {
        case .idle:return "随声"
        case .picking:return "选择会话"
        case .proposed:return "核对目标"
        // A preview that was confirmed is a choice, not a failed connection.
        case .held:return limited ? "已选目标 · 仅预览" : "等待接通"
        case .tools:return "选择工具"
        }
    }
    func summary(_ tool:SessionTool)->String {
        switch access[tool] ?? .offline {
        case .ready:return "\(directory.filter{$0.tool==tool}.count)条"
        case .denied:return "没有授权读取"
        case .offline:return "还没有连接"
        }
    }
    /// A title as it is read out: with its tool, whenever tools are mixed.
    func spoken(_ address:CallAddress)->String {
        (tagged ? address.tool.label+"的" : "")+String(address.title.prefix(26))
    }
    var narration:String {
        if stage == .tools {
            let names=zip(Self.numbers,SessionTool.allCases).map { number,tool in
                number+"，"+tool.label+"，"+summary(tool)
            }
            return message+names.joined(separator:"。")+"。"
        }
        guard stage == .picking, !candidates.isEmpty else {return message}
        let names = zip(Self.numbers,candidates).map { number,address in
            number+"，"+spoken(address)
        }
        let place = scope.map{$0.label+"里"} ?? ""
        let count = candidates.count > 3 ? "先说前三条。" : scope == nil ? "" : "有\(candidates.count)条。"
        return place + count + names.joined(separator:"。") + "。说序号，或再补一个词。"
    }

    /// Tool states sent with a catalogue, as a small JSON object. An unknown
    /// tool or state refuses the catalogue.
    static func closedTools(_ raw:String?)->[SessionTool:Access]? {
        guard let raw else {return [:]}
        guard raw.utf8.count < 400,
              let map=try? JSONDecoder().decode([String:String].self,from:Data(raw.utf8)) else {return nil}
        var out=[SessionTool:Access]()
        for (name,state) in map {
            guard let tool=SessionTool.named(name),let value=Access(rawValue:state),out[tool] == nil else {return nil}
            out[tool]=value
        }
        return out
    }

    /// The production launch always binds in preview mode. Only the in-process
    /// test double exercises a real consume/ack cycle with synthetic endpoints.
    /// `current` is the session ID inside `tool`. A tool reported as closed
    /// contributes nothing, whatever the list says.
    mutating func bind(_ addresses:[CallAddress],current:String,tool:SessionTool = .codex,
                       closed:[SessionTool:Access] = [:],preview:Bool = true) -> Bool {
        let open=addresses.filter { closed[$0.tool] == nil || closed[$0.tool] == .ready }
        let key=tool.rawValue+":"+current
        guard CallAddress.accepted(open,current:key) else {return false}
        reset()
        directory = open;currentKey = key
        previousKey = nil;limited = preview
        access = [:]
        for name in SessionTool.allCases {
            let state:Access
            if open.contains(where:{$0.tool==name}) {state = .ready}
            else if closed[name] == .denied {state = .denied}
            else {state = .offline}
            access[name]=state
        }
        return true
    }
    /// Back to the paired conversation. Only an explicit "取消" or "回到原
    /// 会话" (or a new catalogue, or the end of the call) comes through here.
    mutating func reset() {
        stage = .idle;candidates.removeAll();message = "";handoffPending = false;ticket += 1
        scope = nil;wanted = "";trail.removeAll()
    }
    mutating func present(_ list:[CallAddress],explanation:String? = nil) -> Effect {
        handoffPending = false;ticket += 1
        candidates = list;stage = .picking
        message = explanation ?? "说第几个，也可以说主题。"
        return .local
    }
    mutating func propose(_ value:CallAddress,note:String = "") -> Effect {
        if value.key == currentKey {
            // Pointing at the paired session is not a way out of a selection
            // or a preview: what is said next would go straight to it.
            message = holding ? "这是当前会话。说取消回到原会话，或选别的。" : "已经在这个会话里。"
            return .local
        }
        ticket += 1
        handoffPending = false
        candidates = [value];stage = .proposed
        let place = mixed ? value.tool.label+"的" : ""
        message = note+"找到"+place+"「"+String(value.title.prefix(36))+"」。"+(limited ? "只预览，不发消息。说确认或取消。" : "说确认转接，或取消。")
        return .local
    }
    /// One step along the list, inside the chosen tool when there is one.
    /// It stops at either end: no wrapping, and no stepping into another tool.
    mutating func move(_ amount:Int) -> Effect {
        let list=lane
        guard !list.isEmpty else {return noDirectory()}
        let anchor=destination?.key ?? currentKey
        guard let base=list.firstIndex(where:{$0.key==anchor}) else {
            if amount > 0 {return propose(list[0])}
            message="当前会话不在"+(scope?.label ?? "这个列表")+"里。说下一个，从第一条开始。"
            return .local
        }
        let index=base+amount
        guard list.indices.contains(index) else {
            message = amount<0 ? "这已经是第一条了。" : "这已经是最后一条了。"
            return .local
        }
        return propose(list[index])
    }
    mutating func noDirectory() -> Effect {
        reset();message="还没有可选的会话。请先连接会话列表。"
        return .local
    }
    /// Ask which tool. `topic` is searched inside the tool that is chosen.
    private mutating func offerTools(topic:String = "",note:String = "") -> Effect {
        handoffPending = false;ticket += 1
        candidates = [];stage = .tools;scope = nil
        wanted = topic
        message=note+"说工具名或序号，或说取消。"
        return .local
    }
    /// The tool was chosen in the tool list: its sessions, or the waiting topic in it.
    private mutating func enter(_ tool:SessionTool) -> Effect {
        scope=tool
        let topic=wanted
        wanted=""
        if !topic.isEmpty {return search(topic,narrowing:false)}
        return present(lane)
    }
    /// The tool is not open to this call. Say so, and search nothing else.
    private mutating func closed(_ tool:SessionTool) -> Effect {
        let why = access[tool] == .denied ? "没有授权读取它的会话" : "还没有连接"
        message=tool.label+why+"。没有改用别的工具。说别的工具名，或说取消。"
        return .local
    }
    private mutating func undo() -> Effect {
        guard let step=trail.popLast() else {
            message="已经是第一步了。说取消，回到原会话。";return .local
        }
        stage=step.stage;candidates=step.candidates;scope=step.scope;wanted=step.wanted
        message="已撤回。"+step.message
        handoffPending=false;ticket+=1;rewound=true
        return .local
    }
    /// Titles for a topic. With no tool chosen every open tool is searched,
    /// and a topic that more than one tool has is listed, never decided here.
    private mutating func search(_ key:String,narrowing:Bool) -> Effect {
        var note=""
        var list:[CallAddress]
        if scope == nil, !narrowing {
            list=hits(key,in:directory)
            let owners=Set(list.map(\.tool))
            if owners.count > 1 {
                return present(list,explanation:"几个工具里都有相符的会话。说序号，或说工具名。")
            }
            if let only=owners.first, only != home {note=home.label+"里没有，这是"+only.label+"里的。"}
        } else {
            list=hits(key,in:narrowing ? candidates : lane)
            if list.isEmpty && narrowing {list=hits(key,in:lane)}
        }
        guard !list.isEmpty else {
            let place=scope.map{"在"+$0.label+"里"} ?? ""
            return present([],explanation:place+"没找到相符的标题。"+(scope == nil ? "" : "没有去别的工具里找。")+"再给我一个关键词，或说取消。")
        }
        return list.count == 1 ? propose(list[0],note:note) : present(list,explanation:note+"有几条都像。说序号或再补一个词。")
    }

    /// How a sentence reads against this directory. A Latin name before
    /// "的" that no title contains stands where a tool goes; a name that was
    /// not understood inside the tool list is the same doubt.
    func sense(_ words:String)->RouteSense {
        let base=RouteSense.judge(words,selecting:holding,choosingTool:stage == .tools)
        guard scope == nil, case .command(let request)=base, request.tool == nil,
              case .topic(let key)=request.phrase else {return base}
        if stage == .tools {
            return key.contains(where:{$0.isASCII && $0.isLetter}) ? .unclear(.tool,topic:wanted) : base
        }
        // Only the very same letters in a title make the name a title word:
        // a near match would be a guess at what was said.
        if let slot=RouteSense.slot(in:key),
           !directory.contains(where:{TurnText.key($0.title).contains(slot.name)}) {
            return .unclear(.tool,topic:slot.rest)
        }
        // "切到主分支": outside a selection, a bare name that is no title
        // here is talk about code. With a word for a session, a tool, or a
        // title that is there, it stays a request and is answered here.
        if !holding, RouteSense.bare(words), hits(key,in:directory).isEmpty {return .ordinary}
        return base
    }

    mutating func handle(_ words:String)->Effect {
        let before=Step(stage:stage,candidates:candidates,scope:scope,wanted:wanted,message:message)
        rewound=false
        let effect=route(words)
        let moved=stage != before.stage || scope != before.scope || candidates != before.candidates
        // Each step of a selection can be taken back, one at a time.
        if moved, !rewound, before.stage != .idle, stage != .idle {
            trail.append(before)
            if trail.count > 8 {trail.removeFirst()}
        }
        return effect
    }
    private mutating func route(_ words:String)->Effect {
        var request=RouteRequest(phrase:.none,tool:nil)
        switch sense(words) {
        case .ordinary:
            guard holding else {return .pass}
        case .command(let asked):
            request=asked
            guard request.phrase != .none || holding else {return .pass}
        case .unclear(let doubt,let topic):
            // Nothing is carried out on a guess, and nothing leaves this Mac.
            guard !directory.isEmpty else {return noDirectory()}
            if handoffPending {message="正在等目标接通，或者说取消。";return .local}
            if doubt == .verb {
                message="没听清。要切换会话，请说「切到」加工具名或标题。"+(holding ? "说取消回到原会话。" : "")
                return .local
            }
            return offerTools(topic:topic,note:doubt == .clash ? "听到了两个工具。" : "没听清是哪个工具。")
        }
        let command=request.phrase
        if command == .cancel {
            reset();message="已取消，还在原会话。";return .local
        }
        guard !directory.isEmpty else {return noDirectory()}
        if handoffPending {message="正在等目标接通，或者说取消。";return .local}
        if command == .undo {return undo()}
        if command == .tools {return offerTools()}
        let choosing = stage == .tools
        let sifting = stage == .picking && !candidates.isEmpty
        if let tool=request.tool {
            // Narrow first. A tool that is not open is said so, and no other is searched.
            guard access[tool] == .ready else {return closed(tool)}
            scope=tool
        }
        let narrowing = sifting && request.tool == nil
        let pool = narrowing ? candidates : lane
        switch command {
        case .previous: return move(-1)
        case .next: return move(1)
        case .list:
            if let tool=request.tool {
                if choosing {return enter(tool)}
                // A tool named inside a list keeps what the list already found.
                let own=candidates.filter{$0.tool==tool}
                if sifting, own.count == 1 {return propose(own[0])}
                if sifting, own.count > 1 {return present(own,explanation:"有\(own.count)条。说序号或再补一个词。")}
            }
            // The tool is in the heading and in what is read out; not here again.
            return present(lane)
        case .back:
            if holding {reset();message="已回到原会话。";return .local}
            guard let key=previousKey, let target=directory.first(where:{$0.key==key}) else {
                message="没有更早的转接记录。";return .local
            }
            return propose(target)
        case .last:
            return pool.last.map{ propose($0) } ?? noDirectory()
        case .ordinal(let n):
            if choosing {
                guard n>0,SessionTool.allCases.indices.contains(n-1) else {
                    message="没有这个序号。说工具名，或说取消。";return .local
                }
                let tool=SessionTool.allCases[n-1]
                guard access[tool] == .ready else {return closed(tool)}
                return enter(tool)
            }
            guard n>0,pool.indices.contains(n-1) else {
                message="没有这个序号。说一个列表里的序号。";return .local
            }
            return propose(pool[n-1])
        case .topic(let key):
            if choosing, request.tool == nil {
                message="没听出是哪个工具。说 Codex、AGY 或 Claude Code，或说取消。";return .local
            }
            return search(key,narrowing:narrowing)
        case .again:return .local
        case .confirm:
            guard stage == .proposed,let address=destination else {
                if stage == .held {
                    message = limited ? "已经选好，仅预览。说取消回到原会话。" : "目标还没有接通。说取消，回原会话。"
                } else {message="请先说要切到哪条会话。"}
                return .local
            }
            stage = .held;ticket+=1
            if limited {
                message="已选好，仅预览。没有切换，也没有发送；后面的话留在本机。说取消回到原会话。";return .local
            }
            handoffPending = true
            message="正在等待新会话接通。"
            return .request(address.key)
        case .none, .cancel, .undo, .tools:
            message = choosing ? "说工具名或序号，或说取消。" : "还在选择会话。说一个标题，或说取消。";return .local
        }
    }
    private func hits(_ key:String,in pool:[CallAddress])->[CallAddress] {
        let titles=pool.map(\.title)
        var ranks=TitleRecall.rank(key,titles:titles)
        if ranks.isEmpty {
            // A short generic bilingual fallback, never inferred from a
            // person's other chats. Keep exact matches in the original language.
            var alternate=key
            for (term,label) in Self.bilingual where alternate.contains(term) {
                alternate=alternate.replacingOccurrences(of:term,with:" "+label+" ")
            }
            if alternate != key {ranks=TitleRecall.rank(alternate,titles:titles)}
        }
        return ranks.compactMap {pool.indices.contains($0) ? pool[$0] : nil}
    }
    private static let bilingual = [
        ("语音识别","ASR"),("语音合成","TTS"),("开源","open source"),("代码仓库","repo"),
        ("广告","ads"),("关键词","keywords"),("音乐","music"),("文档","docs"),("下载","downloads"),
        ("语音","voice"),("邮件","mail"),("调试","debug"),("测试","test")
    ]
    /// `id` is the destination's identity (`key`), tool included.
    mutating func acknowledge(id:String,stamp:Int,connected:Bool)->Bool {
        guard stamp == ticket, handoffPending, !limited, stage == .held,
              id==destination?.key else {return false}
        handoffPending=false
        guard connected else {
            message="没有接通。内容没有发出，可以说取消。";return false
        }
        previousKey=currentKey
        currentKey=id
        reset()
        message="已接通。"
        return true
    }
}
