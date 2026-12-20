import AppKit
import SwiftUI
import AVFoundation
import Combine

@available(macOS 26.0,*)
@MainActor
final class Conversation: NSObject, ObservableObject {
    enum State { case warming, ready, connecting, listening, standby, muted, offline, done }
    @Published var stage = State.warming
    @Published var me = ""
    @Published var reply = ""
    @Published private(set) var localCheck = false
    @Published private(set) var question:SpokenQuestion?
    @Published private(set) var answerNote=""
    @Published var partial = ""
    @Published var notice = ""
    @Published var source = ""
    @Published var level = 0.0
    @Published var speaking = false
    @Published var readAloud = true
    @Published var turn = 0
    @Published var answered = 0
    let pipe: LabChannel
    private let back: ReplyPipe
    private let mic = VoiceMic()
    private let asr = MLXSpeech()
    private let speaker = SpokenReply()
    private let fixedReply = WakeReply()
    private(set) var cueReady = false
    enum VoiceState { case preparing, available, failed }
    @Published var tone = VoiceTone.standard
    @Published var voiceState = VoiceState.preparing
    @Published private(set) var routes=CallRouter()
    @Published private(set) var showRoute=false
    /// The voice list a spoken request opened. Numbers pick a voice only here.
    @Published private(set) var tonePicker:[VoiceTone]?
    /// "锁屏时允许双呼对话": this call only, off unless the user turns it on.
    @Published private(set) var lockWake = false
    /// After a lock signal: plain talk only, until the user confirms at the desk.
    @Published private(set) var guarded = false
    /// The system's last report: display awake and protected data available.
    /// It is a report, not proof that anybody unlocked anything.
    @Published private(set) var deskOpen = true
    /// A sentence that looks like a move between sessions, with one part the
    /// first recogniser did not get. It waits on this Mac for a second
    /// hearing, and nothing of it is carried out or guessed until then. It
    /// names a destination, so it is never sent to the paired conversation,
    /// whatever the second hearing makes of it: not as a turn, not merged
    /// into a later one, not as a hint for a recogniser.
    private struct Held {
        let line:Int
        let words:String
    }
    private var doubt:Held?
    private var second:Task<Void,Never>?
    private var secondClock:Task<Void,Never>?
    /// True while such a sentence is waiting.
    @Published private(set) var checking = false
    /// How many sentences went on to the paired conversation.
    private(set) var forwarded = 0
    /// Synthetic runs only: hold a doubtful sentence as if reliable audio
    /// existed, and wait for `secondHearing(_:line:)` to stand in for the
    /// second recogniser. Off, a synthetic run has no audio to hear again.
    var replaysSecondHearing = false
    private static let secondLimit:UInt64 = 4_000_000_000
    private var echo = EchoGuard()
    private var thought = SpokenThought()
    private var lastInputEnd = 0.0
    @Published private(set) var timing = VoiceTiming()
    private var timer: Timer?
    private var preheat: Task<Void,Never>?
    private var opening: Task<Void,Never>?
    private var tasks = [Int:Task<Void,Never>]()
    private var proposed: (line:Int, text:String)?
    private var lastFinal = -1.0, lastInput = 0.0, lastVoice = 0.0, saidUntil = 0.0
    /// When the loudspeaker last fell silent.
    private var stoppedAt = 0.0
    private var epoch = 0, buffered = "", lastSpoken = "", playID = 0
    private var needsWarmup = false
    private var pending: Task<Void,Never>?
    private var joined = [SpokenSegment]()
    private var wakeTurn = false
    private var wake = DoubleWake()
    private var interruptedAt = 0, lastDelivery = 0.0
    /// "只听我说". With it on, the call's microphone goes through
    /// `owner` instead of `mic`, and only utterances the verifier admits
    /// are transcribed at all. The two never run side by side.
    let owner: OwnerFilter
    private var ownerWatch: AnyCancellable?
    private var ownerMark = ""
    /// A short local word about the last utterance that was turned away.
    @Published private(set) var ownerNote = ""
    /// Utterances waiting for the verifier, oldest first. A handful at most.
    private var waiting = [OwnerUtterance]()
    private var screening: Task<Void,Never>?
    /// Mute, standby, lock, hang-up: whatever was waiting or under way is old.
    private var shield = 0
    /// How many utterances were turned away, and how many went on to be transcribed.
    private(set) var refused = 0, admitted = 0
    /// Synthetic runs only: stands in for the local recogniser, so that a
    /// run with no model can follow an admitted utterance to its words.
    var transcriber: FinalSpeech?
    var onState: ((State)->Void)?
    var now: Double { ProcessInfo.processInfo.systemUptime }
    var connected: Bool { stage == .listening || stage == .standby }
    var ended: Bool { stage == .done || stage == .offline }
    var canBegin: Bool { stage == .ready || stage == .muted }

    /// `owner` is shared by every call of one app run. Left out, the app
    /// builds the real one, and a synthetic run one that has no store, no
    /// verifier and no microphone.
    init(_ path: String?, synthetic: Bool = false, owner: OwnerFilter? = nil) {
        let actual = synthetic ? nil : (path ?? "")
        pipe = LabChannel(path: actual)
        back = ReplyPipe(path: actual,channel:pipe)
        self.owner = owner ?? (synthetic ? OwnerFilter.detached() : OwnerFilter.standard())
        super.init()
        ownerWatch = self.owner.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            // The menu shows where the filter stands and whether its
            // microphone is open. It is told once the change has landed,
            // and only when one of those actually changed.
            DispatchQueue.main.async { [weak self] in
                guard let self else {return}
                let mark="\(self.owner.standing)|\(self.owner.capturing)|\(self.owner.setup == nil)"
                guard mark != self.ownerMark else {return}
                self.ownerMark=mark
                self.onState?(self.stage)
            }
        }
    }
    func change(_ new:State) {
        stage = new
        onState?(new)
    }
    static let connectionTip = "请让要接通的编程会话运行应用内的 bridge.py。连接后点「接通对话」才会开麦。"
    func warm() {
        guard stage == .warming else { return }
        guard pipe.demo || (pipe.openForTests && back.usable) else {
            change(.offline)
            notice = Self.connectionTip
            return
        }
        cueReady = fixedReply.prepare(silent:pipe.demo)
        if pipe.demo { voiceState = .available;change(.ready); return }
        if !cueReady {pipe.send("no_cue")}
        timer = Timer.scheduledTimer(withTimeInterval:0.08,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        if let timer { RunLoop.main.add(timer,forMode:.common) }
        pipe.send("warming")
        preheat = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.asr.prepare(.qwen)
                guard !self.ended, !Task.isCancelled else { return }
                self.change(.ready)
                self.pipe.send("ready")
            } catch {
                guard !self.ended, !Task.isCancelled else { return }
                self.needsWarmup = true
                self.notice = "普通对话可用系统听写，转写会发给桥接终端。「只听我说」需另装 Qwen3-ASR。"
                self.change(.ready)
                self.pipe.send("system_only")
            }
            self.prepareVoice()
        }
    }

    func start() {
        guard canBegin else { return }
        // No call is opened while the setup of the filter is on the screen,
        // whatever step it is at and wherever the request comes from.
        if owner.setup != nil {
            notice = "先关闭「只听我说」的设置，再接通对话。"
            return
        }
        // A synthetic run never takes the ordinary path: it has no microphone.
        guard !pipe.demo || owner.protecting || owner.blocking else { return }
        let from = stage
        change(.connecting)
        notice = ""
        epoch += 1
        let rev = epoch
        opening = Task { [weak self] in
            guard let self else { return }
            // Every start waits for the store: until it has answered, and
            // while a change to it is under way, nothing is known about
            // whether this call has to be filtered.
            await self.owner.settle()
            guard self.epoch == rev, !Task.isCancelled else { return }
            if self.owner.setup != nil {
                self.change(from)
                self.notice = "先关闭「只听我说」的设置，再接通对话。"
                return
            }
            if self.owner.blocking {
                // The filter was asked for and cannot be given. No
                // microphone, rather than one that listens to everybody.
                self.mute("「只听我说」现在读不到保存的声音特征，所以没有开麦。请在「只听我说」里重试、重新登记，或删除记录后按普通方式接通。")
                return
            }
            if self.owner.protecting {
                await self.startProtected(rev)
                return
            }
            // Asked again now that the store has answered: a synthetic run
            // stops here, before anything that could ask for a microphone.
            guard !self.pipe.demo else { self.change(from);return }
            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for:.audio)
            }
            guard self.epoch == rev, !Task.isCancelled else { return }
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {
                self.change(.ready)
                self.notice = "麦克风未接通。请在「隐私与安全性 → 麦克风」允许随声·对话。"
                self.pipe.send("mic_unavailable")
                return
            }
            do {
                self.lastFinal = -1
                try await self.mic.start(vocabulary:TurnText.terms + [DoubleWake.name,"小K","Git","Python","Swift","Docker","API","会话","转接","第二个","第三个","延迟","AGY","Claude Code","Antigravity","切换工具","音色","男声","女声","撤回"],
                    refine:true, onSegment:{ [weak self] s in self?.hear(s) },
                    level:{ [weak self] value in
                        guard let self, self.stage == .listening else { return }
                        self.level = value
                        if value > 0.055 && !self.speaking { self.lastInput = self.now }
                    },
                    onError:{ [weak self] _ in self?.mute("听写已中断，麦克风关闭。点「继续对话」重连。") })
                guard self.epoch == rev,!Task.isCancelled else {return}
                self.change(.listening)
                self.notice = ""
                // A selection that was set apart is still set apart, and says so.
                if self.routes.holding && !self.guarded {self.showRoute = true}
                self.pipe.send("user_start")
                self.pipe.send("listening")
                if self.needsWarmup {self.retryModel()}
            } catch {
                guard self.epoch == rev, !Task.isCancelled else { return }
                self.mute("无法启动麦克风或本机普通话听写。请检查输入设备。")
            }
        }
    }

    // MARK: 只听我说

    /// The protected way in. No recogniser is attached to the microphone:
    /// `owner` hands over whole utterances, and each one is checked before
    /// anything else may look at it.
    private func startProtected(_ rev:Int) async {
        // A protected call cannot fall back to system dictation.
        if needsWarmup && !pipe.demo {
            do {
                try await asr.prepare(.qwen)
                guard epoch == rev, !Task.isCancelled else {return}
                needsWarmup = false
            } catch {
                guard epoch == rev, !Task.isCancelled else {return}
                change(.ready)
                notice = "「只听我说」需本机 Qwen3-ASR。请检查模型安装后再接通，麦克风未打开。"
                return
            }
        }
        guard await owner.permitted() else {
            guard epoch == rev, !Task.isCancelled else {return}
            change(.ready)
            notice = "麦克风未接通。请在「隐私与安全性 → 麦克风」允许随声·对话。"
            pipe.send("mic_unavailable")
            return
        }
        guard epoch == rev, !Task.isCancelled else {return}
        do {
            lastFinal = -1
            try await owner.open(level:{ [weak self] value in
                guard let self, self.stage == .listening else {return}
                self.level = value
            }, onUtterance:{ [weak self] sound in self?.screen(sound) },
               onError:{ [weak self] why in self?.mute(why) })
            guard epoch == rev, !Task.isCancelled else {owner.close();return}
            change(.listening)
            notice = ""
            ownerNote = ""
            if routes.holding && !guarded {showRoute = true}
            pipe.send("user_start")
            pipe.send("listening")
            if needsWarmup {retryModel()}
        } catch {
            guard epoch == rev, !Task.isCancelled else {return}
            owner.close()
            mute((error as? MindFailure)?.errorDescription ?? "「只听我说」没能启动，麦克风没有打开。")
        }
    }
    /// One utterance from the protected microphone. They are checked one
    /// at a time, in order; while one is with the verifier, a few more may
    /// wait, and the oldest of those is dropped when more arrive.
    private func screen(_ sound:OwnerUtterance) {
        guard connected, owner.protecting else {return}
        if waiting.count >= 3 {waiting.removeFirst()}
        waiting.append(sound)
        guard screening == nil else {return}
        let rev=shield
        screening = Task { [weak self] in
            while let self, self.shield == rev, !self.waiting.isEmpty {
                await self.pass(self.waiting.removeFirst(),rev)
            }
            if let self, self.shield == rev {self.screening=nil}
        }
    }
    /// The verifier first. Only an utterance it admits is transcribed, and
    /// only its words go on to `hear`, where the wake word, the commands
    /// and the paired conversation are. A refusal is quiet: nothing is
    /// transcribed, sent, spoken or woken, and a short note stays on screen.
    private func pass(_ sound:OwnerUtterance,_ rev:Int) async {
        let outcome=await owner.admit(sound)
        guard shield == rev, connected, owner.protecting else {return}
        guard outcome == .passed else {
            refused += 1
            switch outcome {
            case .refused(.tooShort): ownerNote = stage == .standby ? "太短了。请连着说「小K小K，能听见我说话吗？」" : "太短的话不算数。请说一句完整的话，一秒以上。"
            case .refused(.unavailable): ownerNote = "声纹核对刚才没成功，那段话已忽略。请再说一次。"
            default: ownerNote = "有一段声音没通过筛选，已忽略。"
            }
            return
        }
        ownerNote = ""
        let clip=VoiceClip(rate:sound.frames.rate,samples:sound.frames.samples.withUnsafeBufferPointer{Data(buffer:$0)})
        let terms=CodingLexicon.hints(base:TurnText.terms,recentAssistantText:reply)
        let reader:FinalSpeech=transcriber ?? asr
        let words:String
        do {words=try await reader.read(clip,terms:terms)} catch {
            guard shield == rev, connected else {return}
            needsWarmup = true
            ownerNote = "本机转写刚才没成功，请再说一次。"
            retryModel()
            return
        }
        guard shield == rev, connected, owner.protecting else {return}
        admitted += 1
        hear(SpokenSegment(text:words,start:sound.start,end:sound.end,final:true,clip:nil))
    }
    /// Waits for the opening and for the utterances already handed over.
    /// For tests: production code never needs to wait for either.
    func settle() async {
        await opening?.value
        await screening?.value
    }
    /// Opens the setup panel. The call is muted first: while the panel is
    /// open nothing is heard, sent or read aloud, and opening it captures
    /// nothing by itself.
    func openOwnerSetup() {
        if connected || stage == .connecting {mute("已静音。设置「只听我说」期间不听、不发送、不朗读。")}
        hush()
        owner.present()
    }
    /// "开始登记": the deliberate step, taken with the call's microphone closed.
    func beginOwnerEnrolment() async {
        if connected || stage == .connecting {mute("已静音。登记期间不听、不发送、不朗读。")}
        await owner.begin()
    }
    /// Close, cancel, Esc: whatever was being collected is thrown away.
    func closeOwnerSetup() {owner.abandon()}
    /// "接通对话" at the end of the setup: closes the panel and starts a
    /// call the ordinary way, by the user's own click. `start` decides
    /// what kind of call that is, and opens no microphone that the filter
    /// has not cleared.
    func connectAfterSetup() {
        owner.abandon()
        start()
    }

    func tick() {
        guard !ended else {return}
        if !back.poll({[weak self] packet in self?.receive(packet)}) {
            finish("编程会话已断开，麦克风已关闭。")
            return
        }
        if stage == .listening, voiceState == .available, !speaking, let proposal = proposed, partial.isEmpty, joined.isEmpty,
           now - lastInput > 0.32 || now - lastDelivery > 1.35 {
            proposed = nil
            if turn == proposal.line {speak(proposal.text,line:proposal.line)}
        }
        if stage == .listening, wakeTurn, !speaking, partial.isEmpty, joined.isEmpty, turn == answered,
           now - max(lastVoice,lastDelivery) > 30 {
            standby()
        }
    }

    /// Titles come only from the catalogue an authorised bridge wrote into
    /// the private pipe. Every entry carries its tool (Codex when the field
    /// is absent, as in the old single-tool format); a tool reported as not
    /// ready contributes nothing; an abnormal title is hidden. Nothing here
    /// scans a machine, a process or an API.
    func readDirectory(_ header:[String:String]) {
        guard [.warming,.ready,.muted].contains(stage),!guarded,!routes.holding,let origin=header["origin"],
              let raw=header["catalog"],raw.utf8.count<6000,
              let list=try? JSONDecoder().decode([CallAddress].self,from:Data(raw.utf8)),
              let home=SessionTool.named(header["origin_tool"] ?? "codex"),
              let closed=CallRouter.closedTools(header["tools"]),
              routes.bind(list.filter(\.presentable),current:origin,tool:home,closed:closed) else {
            pipe.send("catalog_rejected")
            return
        }
        let hidden=list.count-list.filter(\.presentable).count
        var info=["count":String(routes.directory.count)]
        if hidden > 0 {info["reason"]="hidden \(hidden)"}
        pipe.send("catalog_ready",info:info)
    }

    /// A turn answered on this Mac. Late recognition and old answers are cut
    /// off, and nothing of the turn reaches the paired conversation.
    private func keepLocal(_ id:Int) {
        epoch+=1
        tasks.values.forEach{$0.cancel()};tasks.removeAll()
        interruptedAt=id;answered=id
        thought=SpokenThought()
        timing=VoiceTiming()
        partial="";me="";reply=""
        localCheck=false
        source=""
        lastDelivery=now
        question=nil;answerNote=""
    }
    /// A short reply from this Mac itself, shown and read like any other.
    private func answer(locally text:String,to words:String,id:Int,reason:String) {
        me=words
        reply=text
        localCheck=true
        pipe.send("link_check",info:["line":String(id),"reason":reason])
        if readAloud && voiceState != .failed && !pipe.demo {proposed=(id,text)}
    }

    /// Intercept navigation, including all subsequent selection turns, entirely
    /// before the conversation sink. No title, ID or reply exits this device.
    /// This holds with no catalogue too: a request to move is answered here,
    /// never passed on as talk. A sentence that only resembles such a request
    /// is held for a second hearing when its own audio is at hand.
    @discardableResult private func navigate(_ words:String,id:Int,clip:VoiceClip? = nil)->Bool {
        let sense=routes.sense(words)
        if guarded {
            // Restricted: no title is read out, listed or chosen. Say so, here.
            if sense == .ordinary {return false}
            if case .command(let asked)=sense, asked.phrase == .none {return false}
            keepLocal(id)
            showRoute=false
            answer(locally:"现在是受限待命，不能查看或切换会话。回到电脑点「解锁确认」后再试。",to:words,id:id,reason:"locked")
            return true
        }
        if case .unclear(let kind,_)=sense, kind != .clash,
           pipe.demo ? replaysSecondHearing : clip != nil && !needsWarmup {
            hold(words,id:id,clip:clip)
            return true
        }
        return carry(words,id:id)
    }
    /// Give the words to the router. Whatever it answers stays on this Mac.
    private func carry(_ words:String,id:Int)->Bool {
        var result=routes
        let effect=result.handle(words)
        if effect == .pass {return false}
        routes=result
        // Don't let a late ASR result or an old answer speak over a choice.
        keepLocal(id)
        tonePicker=nil
        showRoute=true
        pipe.send("route",info:["line":String(id),"reason":routes.stage.rawValue,
                              "count":String(routes.candidates.count),"reply_ms":elapsed(since:lastVoice)])
        if readAloud && voiceState == .available && !pipe.demo {
            speak(routes.narration,line:id)
        }
        return true
    }

    // MARK: A second hearing for a doubtful control sentence

    /// Keep the sentence here and hear its own audio once more, with the
    /// public tool names as the only hints: never a session title, and never
    /// audio from before the wake word (a sentence that followed the wake
    /// word carries no clip, so it is not held at all).
    private func hold(_ words:String,id:Int,clip:VoiceClip?) {
        dropDoubt()
        doubt=Held(line:id,words:words)
        checking=true
        // An open selection keeps its panel; otherwise the sentence is
        // shown as waiting, not an earlier answer about sessions.
        if !routes.holding {showRoute=false}
        // What is on the screen now is this sentence waiting: not the reply
        // or the question that an earlier turn left there.
        reply="";localCheck=false
        question=nil;answerNote=""
        me=words
        source="本机复听中"
        // Tells the bridge that this line is not a question for it.
        pipe.send("route",info:["line":String(id),"reason":"rehear"])
        guard !pipe.demo, let clip else {return}
        let terms=SessionTool.spokenNames+["切到","会话"]
        second=Task { [weak self] in
            guard let self else {return}
            do {
                let heard=try await self.asr.read(clip,terms:terms)
                guard !Task.isCancelled else {return}
                self.settle(id,heard:heard)
            } catch {
                guard !Task.isCancelled else {return}
                self.needsWarmup=true
                self.settle(id,heard:nil)
            }
        }
        secondClock=Task { [weak self] in
            try? await Task.sleep(nanoseconds:Conversation.secondLimit)
            guard let self, !Task.isCancelled else {return}
            self.settle(id,heard:nil)
        }
    }
    /// The second hearing arrived, failed (`nil`) or ran out of time. An
    /// answer for a sentence that is no longer the one waiting is dropped:
    /// a mute, a hang-up, a lock, an interruption or a newer sentence has
    /// already let go of it.
    private func settle(_ id:Int,heard:String?) {
        guard let held=doubt, held.line == id else {return}
        dropDoubt()
        guard stage == .listening, turn == id, !guarded else {return}
        let words=heard.map{String($0.prefix(510))}
        // A clear request is carried out here; one that is still unclear, or
        // names a tool that cannot be told, gets the router's local question.
        if carry(words ?? held.words,id:id) {return}
        // Anything else the second hearing made of it (a refusal, something
        // that now reads like talk) ends here too, with a short word from
        // this Mac. Neither hearing of a held sentence is ever passed on:
        // the user goes on with the next sentence, which is sent as usual.
        keepLocal(id)
        showRoute=false
        let declined=words.map(RouteSense.declines) ?? false
        answer(locally:declined ? "好，不切换。" : "没听清，这句没有发送。要切换会话请再说一次，别的话直接接着说。",
               to:held.words,id:id,reason:"rehear")
    }
    @discardableResult private func dropDoubt()->Bool {
        let waiting=doubt != nil
        doubt=nil;checking=false
        second?.cancel();second=nil
        secondClock?.cancel();secondClock=nil
        return waiting
    }
    /// Synthetic runs only: what the second recogniser returned for the
    /// sentence held as `line`; `nil` for a failure or a timeout. Together
    /// with `hear` this replays "first draft, then asynchronous second
    /// hearing" on made-up sentences, in any order and as late as wanted.
    func secondHearing(_ text:String?,line:Int) {
        guard pipe.demo else {return}
        settle(line,heard:text)
    }

    /// A spoken request to change the reading voice, or an answer inside the
    /// voice list it opened. The change is local; the words are never sent.
    private func retune(_ words:String,id:Int)->Bool {
        var wanted=TonePhrase.parse(words)
        if wanted == .none,let list=tonePicker {
            wanted=TonePhrase.choice(words,from:list)
            // Anything else closes the list and is an ordinary turn again.
            if wanted == .none {tonePicker=nil}
        }
        guard wanted != .none else {return false}
        keepLocal(id)
        showRoute=false
        let text:String
        if guarded {
            tonePicker=nil
            text="现在是受限待命，不换音色。回到电脑点「解锁确认」后再试。"
        } else {
            switch wanted {
            case .pick(let voice):
                tonePicker=nil
                choose(voice)
                text="已换成"+voice.words+"。"
            case .browse(let list):
                // The whole list is shown, not recited: one short question
                // first. A narrowed list is short enough to read out.
                tonePicker=list
                text=list.count == VoiceTone.allCases.count ? TonePhrase.prompt : TonePhrase.narration(list)
            case .keep:
                tonePicker=nil
                text="好，音色没有换。"
            case .missing:
                text="没有这个序号。说列表里的序号，或说取消。"
            case .again, .none:
                text=TonePhrase.narration(tonePicker ?? VoiceTone.allCases)
            }
        }
        answer(locally:String(text.prefix(210)),to:words,id:id,reason:"tone")
        return true
    }
    private func answersTone(_ text:String)->Bool {
        guard let list=tonePicker else {return false}
        switch TonePhrase.choice(text,from:list) {
        case .pick, .browse: return true
        default: return false
        }
    }
    /// A click in the voice list: one of the voices shown, or `nil` to leave
    /// the voice as it is. Local, like the spoken choice.
    func pickTone(_ voice:VoiceTone?) {
        guard stage == .listening, !guarded, let list=tonePicker else {return}
        hush()
        tonePicker=nil
        localCheck=true
        guard let voice, list.contains(voice) else {reply="好，音色没有换。";return}
        choose(voice)
        reply="已换成"+voice.words+"。"
    }
    func chooseRoute(_ phrase:String) {
        guard stage == .listening, !guarded, !routes.directory.isEmpty else {return}
        hush()
        dropDoubt()
        pending?.cancel();pending=nil
        joined.removeAll();buffered="";partial=""
        turn+=1;lastVoice=now
        _ = navigate(phrase,id:turn)
    }

    func receive(_ packet: [String:String]) {
        if packet["catalog"] != nil {readDirectory(packet);return}
        guard stage == .listening, let n = packet["line"], let line = Int(n), line > 0,
              line == turn, line > interruptedAt, line >= answered,
              let answer = packet["reply"], (1...210).contains(answer.count),
              !answer.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {return}
        if answered == line && reply == answer {return}
        hush()
        answered = line
        localCheck = false
        question=SpokenQuestion(line:line,words:answer,encoded:packet["options"])
        answerNote=""
        reply = answer
        lastDelivery = now
        if readAloud && voiceState != .failed && packet["speak"] != "no" {proposed = (line,question?.narration ?? answer)}
        pipe.send("displayed",info:["line":n,"reply_ms":elapsed(since:lastVoice)])
    }

    private func answerWake() {
        guard !pipe.demo,readAloud,!ended,stage == .listening else {return}
        // The fixed short cue only: a bare wake never asks the speech engine.
        if cueReady && fixedReply.play() {
            guard fixedReply.spoken else { return }
            lastSpoken="请讲"
            saidUntil=now+fixedReply.duration+2.4
            echo.note(lastSpoken,until:saidUntil)
        } else {pipe.send("no_cue")}
    }

    private func acknowledge(_ text:String,id:Int) {
        guard stage == .listening, turn == id, answered == id-1, partial.isEmpty,
              TurnText.isSoundCheck(text) else {return}
        let phrase = "已接通。"
        guard pipe.send("link_check",info:["line":"\(id)"]) else {finish();return}
        answered = id
        localCheck = true
        reply = phrase
        lastDelivery = now
        answerWake()
    }
    private func elapsed(since t:Double)->String { String(Int(max(0,now-t)*1000)) }

    /// Start the engine of the chosen voice's family, and only that one.
    private func prepareVoice() {
        voiceState = .preparing
        speaker.start(tone.family) { [weak self] event in
            guard let self,!self.ended else {return}
            switch event.state {
            case "ready":
                self.voiceState = .available
                self.pipe.send("voice_ready")
            case "first":
                self.pipe.send("buffered",info:["line":"\(self.playID)","speak_ms":self.elapsed(since:self.lastVoice)])
            case "played":
                self.speaking = false
                self.stoppedAt = self.now
                self.saidUntil = self.now+3.3
                self.echo.ended(now:self.now,tail:3.3)
                self.lastDelivery = self.now
                self.pipe.send("spoken",info:["line":"\(self.playID)"])
            case "offline","failed":
                // Text only from here on. The previous voice is not brought back.
                if self.speaking {self.saidUntil = self.now+2.5;self.stoppedAt = self.now}
                self.speaking = false
                self.echo.ended(now:self.now,tail:2.5)
                self.voiceState = .failed
                self.proposed = nil
                self.pipe.send("text_only")
            default:break
            }
        }
    }
    /// From the menu, the window or a spoken request. A voice of the same
    /// family keeps the loaded engine. Another family stops the old engine
    /// first and then loads its own; until it is ready, and if it fails,
    /// replies are text only. The system volume is never touched.
    func choose(_ voice:VoiceTone) {
        hush()
        let moved = voice.family != tone.family
        tone = voice
        readAloud = true
        guard !pipe.demo, !ended else {return}
        if moved || voiceState == .failed {prepareVoice()}
    }
    /// Synthetic runs only: pretend the loudspeaker is saying `text`, so the
    /// echo rules can be checked without a speech engine or any sound.
    func rehearse(_ text:String) {
        guard pipe.demo, stage == .listening else {return}
        lastSpoken = TurnText.key(text)
        echo.began(lastSpoken,now:now)
        speaking = true
    }
    func toggleReading() {
        if voiceState == .failed {choose(tone);return}
        readAloud.toggle()
        if !readAloud {hush()}
    }
    private func speak(_ text:String,line:Int) {
        guard stage == .listening, !pipe.demo, readAloud, line == turn else {return}
        let clean = text.filter{!"*`".contains($0)}.replacingOccurrences(of:"　",with:" ")
        playID = line
        lastSpoken = TurnText.key(clean)
        speaking = speaker.say(clean,as:tone)
        if speaking {echo.began(lastSpoken,now:now)} else {pipe.send("text_only")}
    }
    func hush() {
        proposed = nil
        fixedReply.stop()
        if speaking {
            saidUntil = now + 2.5
            speaking = false
            stoppedAt = now
        }
        // What was being said can still come back through the microphone.
        echo.ended(now:now,tail:2.5)
        speaker.interrupt()
    }
    func interrupt() {
        let wasTalking = speaking || proposed != nil || turn > answered
        dropDoubt()
        hush()
        if wasTalking {
            interruptedAt = turn
            answered = turn
            pipe.send("interrupted",info:["line":"\(turn)"])
        }
    }
    private func discard() {
        epoch += 1
        // Utterances waiting for the verifier, and the one it is looking
        // at, belong to what was: their answers are not acted on.
        shield += 1
        waiting.removeAll()
        screening?.cancel();screening = nil
        ownerNote = ""
        pending?.cancel();pending = nil;joined.removeAll()
        tasks.values.forEach { $0.cancel() }; tasks.removeAll()
        opening?.cancel();opening = nil
        dropDoubt()
        hush()
        thought = SpokenThought()
        localCheck = false
        question=nil;answerNote=""
        timing = VoiceTiming()
        buffered = ""; partial = ""; lastSpoken = ""; me = ""; reply = "";source = ""
        level = 0;answered = turn;interruptedAt = turn
        echo.clear()
        tonePicker = nil
    }
    func mute(_ reason:String = "") {
        guard connected || stage == .connecting else {return}
        change(.muted)
        discard();mic.stop();owner.close()
        wakeTurn = false;wake=DoubleWake()
        notice = reason
        pipe.send("muted")
    }

    // MARK: Leaving the desk

    /// Offered only to a call the user has connected, and only for this call.
    /// Turned off while the call is in restricted standby, the microphone
    /// closes at once: nothing keeps listening that the user has withdrawn.
    func allowLockWake(_ on:Bool) {
        guard connected || !on else {return}
        lockWake = on
        if !on, guarded, connected {mute("已关闭锁屏双呼，麦克风已关闭。回到电脑后点「继续对话」。")}
        onState?(stage)
    }
    /// The system signalled that the desk was left. The signals are a display
    /// going to sleep and protected data becoming unavailable: they are all
    /// an app is told, they prove nothing about who is there, and a lock that
    /// sends neither is not noticed. With such a signal the already open
    /// microphone is kept for the wake word only when the user asked for
    /// that; system sleep and a user switch always close it. No path here
    /// opens a microphone that is closed.
    func away(_ kind:Away) {
        // An enrolment that was under way is thrown away, whatever the call does.
        owner.abandon()
        guard !ended else {return}
        if kind == .screenLocked {deskOpen = false}
        // No title stays on the screen behind any of these.
        showRoute=false
        switch LockPolicy.action(for:kind,connected:connected,opening:stage == .connecting,allowed:lockWake) {
        case .ignore:
            onState?(stage)
        case .mute:
            mute(kind == .screenLocked ? "收到系统的熄屏或锁定信号，麦克风已关闭。回到电脑后点「继续对话」。" : "已暂停，回到电脑后点「继续对话」。")
        case .guardedStandby:
            // A call that is choosing or previewing a session is set apart
            // from its paired conversation. Restricted standby would turn it
            // back into plain talk with that conversation, so it gets none:
            // the microphone closes and the selection stays as it was, to be
            // left only by an explicit "取消".
            if routes.holding || doubt != nil {
                mute("收到系统的熄屏或锁定信号。正在选择会话，麦克风已关闭。回到电脑后点「继续对话」。")
            } else {lockDown()}
        }
    }
    /// The option was on: drafts, replies and sound from before the signal
    /// are thrown away, answers still on their way are refused, and only the
    /// wake word is listened for. After a wake the call is plain talk: no
    /// title is read or chosen, no setting is changed.
    private func lockDown() {
        guarded = true
        if stage == .listening {change(.standby)}
        discard()
        wakeTurn = false;wake=DoubleWake()
        routes.reset();showRoute=false
        notice = "收到系统的熄屏或锁定信号。只在本机听「小K小K」，唤醒后只能普通对话。"
        pipe.send("standby",info:["reason":"locked"])
        onState?(stage)
    }
    /// The system's report that the desk is open again. It restores nothing.
    func desk(open:Bool) {
        deskOpen = open
        onState?(stage)
    }
    /// Reached only by a click at the desk, never by speech. The click is
    /// what restores titles and settings; the microphone is left as it is.
    func confirmDesk(protectedDataAvailable:Bool) {
        guard guarded, LockPolicy.mayRestore(protectedDataAvailable:protectedDataAvailable,displayAwake:deskOpen) else {return}
        guarded = false
        if stage != .muted {notice = ""}
        onState?(stage)
    }
    func standby() {
        guard stage == .listening else {return}
        change(.standby)
        discard()
        wakeTurn = false;wake=DoubleWake()
        pipe.send("standby")
    }
    func resume() {
        guard stage == .standby else {return}
        change(.listening)
        wakeTurn = true;wake=DoubleWake()
        lastVoice = now
        pipe.send("awake")
    }
    func finish(_ reason:String = "已挂断，麦克风已关闭。") {
        // Whatever the call's state, even one that has already ended: an
        // enrolment under way is thrown away and the filter's microphone
        // and verifier are closed.
        owner.abandon();owner.rest()
        guard stage != .done else {return}
        change(.done)
        timer?.invalidate();timer = nil
        preheat?.cancel()
        discard()
        mic.stop();asr.close();speaker.close();fixedReply.close()
        notice = reason
        pipe.send("finished",info:["count":String(turn)])
        routes=CallRouter()
        showRoute=false
        guarded=false;lockWake=false
        back.finish();pipe.finish()
    }
    private func retryModel() {
        guard needsWarmup, !pipe.demo, !ended else {return}
        needsWarmup = false
        preheat = Task { [weak self] in
            guard let self else {return}
            do {
                try await self.asr.prepare(.qwen)
                guard !self.ended, !Task.isCancelled else {return}
                self.pipe.send("refiner_ready")
            } catch { self.needsWarmup = true }
        }
    }

    func hear(_ input:SpokenSegment) {
        guard connected, input.end > lastFinal + 0.003 else {return}
        var s = input
        var k = TurnText.key(s.text)
        if s.final {lastFinal = s.end}
        guard !k.isEmpty else {
            if s.final {partial = ""}
            return
        }
        if TurnText.isClosing(k), !lastSpoken.contains(k) || (!speaking && now > saidUntil) {finish();return}
        if s.final && TurnText.isPause(k) {mute();return}
        if stage == .standby || k=="小k" || k.hasPrefix("小k小k") {
            let waiting=stage == .standby
            let rest=wake.consume(s.text,start:s.start,end:s.end,final:s.final)
            if waiting && rest==nil {return}
            if k=="小k" && rest==nil {partial="";return}
            if let rest {
                if waiting {resume()}
                k=TurnText.key(rest)
                if k.isEmpty {
                    lastVoice=now
                    partial=""
                    if speaking || proposed != nil {interrupt()}
                    answerWake()
                    pipe.send("link_check",info:["line":String(turn),"reply_ms":elapsed(since:lastVoice)])
                    return
                }
                if TurnText.isClosing(k) {finish();return}
                if TurnText.isPause(k) {mute();return}
                // Never send the wake phrase, its audio, or speech from before it.
                s = .init(text:rest,start:s.start,end:s.end,final:true,clip:nil)
            }
        } else if s.final {wake=DoubleWake()}
        if speaking || now < saidUntil {
            let quickResponse = !speaking && ["嗯好","对","对的","对了","好","是的","不是","可以","继续","好的"].contains(k)
            let cut = TurnText.isCut(k)
            // The reply heard back: the same words, or names, numbers and
            // short phrases the recogniser wrote with other characters.
            let echoed = TurnText.looksLikeEcho(k,of:lastSpoken) || echo.resembles(k,now:now,lenient:speaking)
            // The voice list asks for words it has just said ("女声"). Once
            // the loudspeaker has been quiet for a moment, a whole answer to
            // that list is the user, not the list heard back.
            let picked = !speaking && s.final && now - stoppedAt > 0.8 && answersTone(s.text)
            if !quickResponse && !picked && echoed && (!cut || lastSpoken.hasPrefix(k)) {
                echo.settled()
                if s.final {partial = ""}
                return
            }
            if speaking && !cut && k.count<3 && !s.final {return}
            // One provisional mishearing of the loudspeaker must not stop it.
            // A cut word, a final, or a second differing result is the user.
            if speaking && !echo.barges(final:s.final,cut:cut,now:now) {return}
            if fixedReply.playing {fixedReply.stop()}
            if speaking || proposed != nil {interrupt()}
        }
        if ["等等","停一下","等一下","先别说","让我说","打住","听我说","先停一下"].contains(k) {
            interrupt();partial = ""; lastVoice = now
            return
        }
        if s.final && ["暂停朗读","关闭朗读","别朗读了"].contains(k) {readAloud = false;hush();partial = "";return}
        if s.final && ["恢复朗读","打开朗读"].contains(k) {choose(tone);partial = "";return}
        if s.final && ["退回待命","回到待命","先待命","进入待命"].contains(k) {standby();return}
        if SpeechPacing.filler(k) {if s.final {partial = ""};return}
        if !s.final {
            let prefix = answered < turn ? me : ""
            partial = String(SpokenThought.join(prefix, buffered+s.text).suffix(520))
            lastInput = now
            if proposed != nil {interrupt()}
            return
        }
        partial = ""
        lastInput = now
        pending?.cancel()
        joined.append(s)
        buffered = joined.map(\.text).joined()
        let deferForTail = SpeechPacing.quietInterval(after:s.text) > 0.6 ||
            ["帮我","比如","我觉得","就是","我的意思是","我想说","你帮我","你把","如果","但是","能不能"].contains(where:k.hasSuffix)
        if deferForTail && joined.count < 4 {
            partial = buffered
            pending = Task { [weak self] in
                try? await Task.sleep(nanoseconds:950_000_000)
                guard !Task.isCancelled, let self, self.stage == .listening else {return}
                self.flush()
            }
        } else { flush() }
    }

    private func processChoice(_ text:String,id:Int) -> String? {
        guard let active=question else {return nil}
        let resolution=active.resolve(text)
        switch resolution {
        case .missing, .repeatList:
            if resolution == .missing {
                answerNote="没有这个序号，请再选一次。"
            } else {answerNote=""}
            answered=id
            interruptedAt=id
            if readAloud && voiceState == .available {speak(String((answerNote+active.narration).prefix(210)),line:id)}
            pipe.send("repeat_choices",info:["line":String(id)])
            return ""
        case .answer(let slot):
            question=nil
            answerNote="你选了「\(active.options[slot])」"
            return "选择\(slot+1) · "+active.options[slot]
        case .other:
            question=nil;answerNote="";return nil
        }
    }
    func flush() {
        guard stage == .listening, !joined.isEmpty else {return}
        var clip = joined.first?.clip
        for part in joined.dropFirst() {
            if let next = part.clip, next.rate == clip?.rate {
                clip?.samples.append(next.samples)
            } else { clip = nil }
        }
        guard let first=joined.first?.start,let last=joined.last?.end else {return}
        let text = String(buffered.prefix(510))
        joined.removeAll(); buffered = "";partial = "";pending = nil
        if let audio = clip, audio.samples.count > 25 * 4 * audio.rate {clip = nil}
        hush()
        // A newer sentence takes the place of one that was waiting for its
        // second hearing: that one is let go, unsent and not carried out.
        let waiting = dropDoubt()
        if waiting {answered = max(answered,turn);interruptedAt = max(interruptedAt,turn)}
        turn += 1
        let id = turn
        lastVoice = now
        if waiting, !routes.holding, RoutePhrase.parse(text,selecting:true) == .cancel {
            keepLocal(id)
            showRoute=false
            answer(locally:"好，已取消。",to:text,id:id,reason:"rehear")
            return
        }
        // Local turns first: a voice request, then the session list. While a
        // session is being chosen, every word belongs to that choice.
        if !routes.holding, retune(text,id:id) {return}
        if navigate(text,id:id,clip:clip) {return}
        deliver(text,id:id,first:first,last:last,clip:clip)
    }
    /// An ordinary turn, on its way to the paired conversation. Only a
    /// sentence that was never held comes through here.
    private func deliver(_ text:String,id:Int,first:Double,last:Double,clip:VoiceClip?) {
        let revision = epoch, started = lastVoice
        showRoute=false
        let fresh = answered >= id-1 || first - lastInputEnd > 6
        lastInputEnd = last
        timing.append(id:id,start:first,end:last,words:text,newTurn:fresh)
        thought.append(text,id:id,new:fresh)
        me = thought.words
        source = owner.protecting ? "已通过筛选 · 本机转写" : clip == nil ? "系统听写" : "正在复听"
        let selection=processChoice(text,id:id)
        if selection=="" {source="等你选择";return}
        let correction = ["改成","不对","我说的是","我的意思","不是","我指的是","刚才"].contains(where:text.contains)
        let kind = selection ?? (correction ? "改口" : "对话")
        guard pipe.send("heard",info:["line":"\(id)","apple":text,"kind":kind]) else {finish();return}
        forwarded += 1
        acknowledge(text,id:id)
        guard let clip, !pipe.demo else {
            pipe.send("unavailable",info:["line":"\(id)","reason":"no_clip"])
            return
        }
        let terms = CodingLexicon.hints(base:TurnText.terms,recentAssistantText:reply)
        if needsWarmup {retryModel()}
        tasks[id] = Task { [weak self] in
            guard let self else {return}
            defer {self.tasks.removeValue(forKey:id)}
            do {
                let heard = try await self.asr.read(clip,terms:terms)
                guard self.stage == .listening, self.epoch == revision, !Task.isCancelled else {return}
                self.acknowledge(heard,id:id)
                self.timing.revise(heard,id:id)
                self.thought.revise(heard,id:id)
                self.me = self.thought.words
                if self.turn == id {self.source = "已复听"}
                self.pipe.send("recognized",info:["line":"\(id)","qwen":heard,"qwen_ms":self.elapsed(since:started)])
            } catch {
                guard self.stage == .listening, self.epoch == revision, !Task.isCancelled else {return}
                if self.turn == id {self.source = "仅系统听写"}
                self.pipe.send("unavailable",info:["line":"\(id)","reason":"decode_failed"])
                self.needsWarmup = true
            }
        }
    }
}
