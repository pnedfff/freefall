import Foundation

/// Checks of "只听我说" for the `--synthetic` run. They drive the real
/// `OwnerFilter`, `OwnerGate`, `VoiceSegmenter`, `VoiceMeasure` and
/// `Conversation`; only the four things handed in are stand-ins: the store
/// is memory, the marker is memory, the verifier is a rule, and the
/// microphone is a button. Nothing here reaches a keychain, a stored
/// preference, a microphone, a permission, a process, a file or a
/// loudspeaker, and every "voice" is a made-up waveform.
@available(macOS 26.0,*)
@MainActor enum OwnerChecks {
    /// Memory, with two ways to misbehave on purpose: it can hold a write
    /// or a removal until it is released, and it can write and then say
    /// that it could not confirm the write.
    final class SlowVault: OwnerVault, @unchecked Sendable {
        let inner=MemoryVault()
        private let gate=DispatchSemaphore(value:0)
        private let lock=NSLock()
        private var stalled=false, waiting=false, lying=false
        func stall() {lock.withLock{stalled=true}}
        func release() {
            lock.withLock{stalled=false}
            gate.signal()
        }
        func lie(_ on:Bool) {lock.withLock{lying=on}}
        var parked:Bool {lock.withLock{waiting}}
        private func pass() {
            guard lock.withLock({stalled}) else {return}
            lock.withLock{waiting=true}
            gate.wait()
            lock.withLock{waiting=false}
        }
        func load() throws -> OwnerRecord? {try inner.load()}
        func save(_ record:OwnerRecord) throws {
            pass()
            try inner.save(record)
            if lock.withLock({lying}) {throw VaultFailure.unverified}
        }
        func remove() throws {
            pass()
            try inner.remove()
        }
    }

    /// What a scenario hands to the filter, and the knobs to make it fail.
    @MainActor final class Stage {
        let store=SlowVault()
        var vault:MemoryVault {store.inner}
        let marker=MemoryMarker()
        private(set) var wires=[FakeWire]()
        private(set) var ears=[FakeEar]()
        var wireMissing=false, failReady=false, failCheck=false, hold=false, holdReady=false, badTemplate=false
        var micAllowed=true, micWorks=true
        var parked:CheckedContinuation<Void,Never>?
        var readyParked:CheckedContinuation<Void,Never>?
        var checks=0, enrolls=0, restored=0, starts=0, stops=0
        private(set) lazy var filter=make()

        /// A filter over this stage's store: called again, it is what the
        /// app builds after a restart.
        func make() -> OwnerFilter {
            OwnerFilter(vault:store,marker:marker,wire:{ [unowned self] in self.wire() },ear:{ [unowned self] in self.ear() })
        }
        /// A record that is already there when the app starts.
        func keep(enabled:Bool = true) {
            vault.raw=OwnerRecord(centroid:Stage.centroid,enabled:enabled)?.encoded
            marker.required=enabled
        }
        private func wire() -> SpeakerWire? {
            guard !wireMissing else {return nil}
            let made=FakeWire(self)
            wires.append(made)
            return made
        }
        private func ear() -> OwnerEar {
            let made=FakeEar(self)
            ears.append(made)
            return made
        }
        /// The microphones that are open right now.
        var open:[FakeEar] {ears.filter{$0.running}}
        func say(_ sound:OwnerUtterance) {open.last?.say(sound)}
        func release() {
            parked?.resume()
            parked=nil
        }
        func releaseReady() {
            readyParked?.resume()
            readyParked=nil
        }
        /// A unit vector of the right size, and nobody's voice.
        static let centroid:Data=vector(1)
        static func vector(_ scale:Float32) -> Data {
            var values=[Float32](repeating:0,count:OwnerRecord.width)
            values[0]=0.6*scale;values[1]=0.8*scale
            return values.withUnsafeBufferPointer{Data(buffer:$0)}
        }
    }

    /// The verifier as a rule: a loud made-up waveform is "the owner", a
    /// quiet one is somebody else.
    @MainActor final class FakeWire: SpeakerWire {
        private unowned let stage:Stage
        private(set) var alive=false, ended=false
        private var clips=0
        private var template:Data?
        init(_ stage:Stage) {self.stage=stage}
        private func live() throws {guard alive, !ended else {throw WireFailure.closed}}
        static func like(_ frames:VoiceFrames)->Bool {(frames.samples.prefix(800).map{abs($0)}.max() ?? 0) > 0.2}
        func ready() async throws {
            if stage.holdReady {await withCheckedContinuation{ (waiting:CheckedContinuation<Void,Never>) in stage.readyParked=waiting }}
            guard !stage.failReady, !ended else {throw WireFailure.missing}
            alive=true
        }
        func enroll(_ frames:VoiceFrames) async throws -> Enrolment {
            try live()
            stage.enrolls += 1
            guard Self.like(frames) else {return .reject(clips)}
            clips += 1
            return clips >= 3 ? .enrolled : .collecting(clips)
        }
        func export() async throws -> Data {
            try live()
            guard clips == 3 else {throw WireFailure.malformed}
            return stage.badTemplate ? Stage.vector(1.001) : Stage.centroid
        }
        func restore(_ template:Data) async throws -> Bool {
            try live()
            guard OwnerRecord.unit(template) else {return false}
            self.template=template
            stage.restored += 1
            return true
        }
        func check(_ frames:VoiceFrames) async throws -> Bool {
            try live()
            stage.checks += 1
            if stage.hold {await withCheckedContinuation{ (waiting:CheckedContinuation<Void,Never>) in stage.parked=waiting }}
            guard !stage.failCheck else {throw WireFailure.timeout}
            return template != nil && Self.like(frames)
        }
        func forget() async throws {clips=0;template=nil}
        func end() {ended=true;alive=false}
    }

    /// The microphone as a button: it hands over what a test says, when
    /// the test says it.
    @MainActor final class FakeEar: OwnerEar {
        private unowned let stage:Stage
        private(set) var running=false
        private var handler:((OwnerUtterance)->Void)?
        private var failure:((String)->Void)?
        init(_ stage:Stage) {self.stage=stage}
        func permitted() async -> Bool {stage.micAllowed}
        func start(longest:Double,onUtterance:@escaping (OwnerUtterance)->Void,level:@escaping (Double)->Void,
                   onError:@escaping (String)->Void) throws {
            guard stage.micWorks else {throw MindFailure.message("无法启动当前麦克风。")}
            running=true
            handler=onUtterance
            failure=onError
            stage.starts += 1
        }
        func stop() {
            if running {stage.stops += 1}
            running=false
            handler=nil
            failure=nil
        }
        func say(_ sound:OwnerUtterance) {handler?(sound)}
        func breakDown() {failure?("输入中断，麦克风已关闭。")}
    }

    /// The local recogniser as a list of lines.
    @MainActor final class FakeReader: FinalSpeech {
        var lines=[String]()
        var failing=false
        private(set) var asked=0
        func read(_ audio:VoiceClip,terms:[String]) async throws -> String {
            asked += 1
            if failing {throw MindFailure.timeout}
            return lines.isEmpty ? "这是通过筛选的一句话。" : lines.removeFirst()
        }
        func close() {}
    }

    private static var at=0.0
    /// Where the made-up clock stands: later than every utterance made so far.
    static var clock:Double {at}
    /// A made-up utterance: loud for "the owner", quiet for anyone else.
    /// It lasts `seconds`, of which the first `voiced` are a tone and the
    /// rest is silence, so duration and voiced time are two numbers.
    static func voice(_ seconds:Double = 2.2,owner:Bool = true,voiced:Double? = nil) -> OwnerUtterance {
        let level:Float = owner ? 0.3 : 0.1
        let spoken=Int((voiced ?? seconds)*16000)
        let samples=(0..<Int(seconds*16000)).map{$0 < spoken ? Float(sin(Double($0)*0.09))*level : 0}
        defer {at += seconds+0.5}
        return OwnerUtterance(frames:VoiceFrames(rate:16000,samples:samples),start:at,end:at+seconds,voiced:voiced ?? seconds)
    }
    private static func until(_ spot:String,_ done:()->Bool) async {
        for _ in 0..<500 where !done() {try? await Task.sleep(nanoseconds:2_000_000)}
        precondition(done(),spot)
    }
    private static func pause() async {try? await Task.sleep(nanoseconds:30_000_000)}

    // MARK: Rules that need no filter

    static func pure() {
        // The record: exactly one unit centroid of 768 bytes, one tag, one flag.
        precondition(KeychainVault.service == "io.github.freefall.dialogue.owner.v1" && KeychainVault.account == "owner")
        precondition(OwnerRecord.tag == "campplus-zh-en-advanced-v1" && OwnerRecord.bytes == 768 && SpeakerRule.threshold == "0.62")
        let record=OwnerRecord(centroid:Stage.centroid,enabled:true)!
        precondition(OwnerRecord(encoded:record.encoded) == record && record.encoded.count < 2048)
        precondition(OwnerRecord(centroid:Stage.centroid.dropLast(4),enabled:true) == nil)
        precondition(OwnerRecord(centroid:Data(count:768),enabled:true) == nil)
        // A unit vector to within 1e-5, as the verifier has it.
        precondition(OwnerRecord.unit(Stage.vector(1.000005)) && !OwnerRecord.unit(Stage.vector(1.0001)) && !OwnerRecord.unit(Stage.vector(0.9999)))
        var odd=[Float32](repeating:0,count:192);odd[0] = .nan
        precondition(OwnerRecord(centroid:odd.withUnsafeBufferPointer{Data(buffer:$0)},enabled:true) == nil)
        let text=Stage.centroid.base64EncodedString()
        for wrong in [#"{"v":1,"tag":"campplus-zh-en-advanced-v1","enabled":true,"centroid":"\#(text)","name":"x"}"#,
                      #"{"v":2,"tag":"campplus-zh-en-advanced-v1","enabled":true,"centroid":"\#(text)"}"#,
                      #"{"v":1,"tag":"another-model","enabled":true,"centroid":"\#(text)"}"#,
                      #"{"v":1,"tag":"campplus-zh-en-advanced-v1","enabled":1,"centroid":"\#(text)"}"#,
                      #"{"v":true,"tag":"campplus-zh-en-advanced-v1","enabled":true,"centroid":"\#(text)"}"#,
                      #"{"v":1,"tag":"campplus-zh-en-advanced-v1","enabled":true,"centroid":"AAAA"}"#,
                      #"{"v":1,"tag":"campplus-zh-en-advanced-v1","enabled":true}"#,"[]",""] {
            precondition(OwnerRecord(encoded:Data(wrong.utf8)) == nil,wrong.prefix(40).description)
        }
        // What may be sent to the verifier.
        let second=VoiceFrames(rate:16000,samples:[Float](repeating:0.25,count:16000))
        precondition(Data(base64Encoded:(try? SpeakerProcess.pack(second)) ?? "")?.count == 64000)
        precondition((try? SpeakerProcess.pack(VoiceFrames(rate:8000,samples:second.samples))) == nil)
        precondition((try? SpeakerProcess.pack(VoiceFrames(rate:16000,samples:[0.1,.nan]))) == nil)
        precondition((try? SpeakerProcess.pack(VoiceFrames(rate:16000,samples:[]))) == nil)
        precondition((try? SpeakerProcess.pack(VoiceFrames(rate:16000,samples:[Float](repeating:0,count:16000*26)))) == nil)
        // No interpreter at a made-up home: no endpoint, rather than another one.
        precondition(SpeakerProcess.Launch.standard(home:URL(fileURLWithPath:"/nonexistent-preview-home")) == nil)
        sound()
    }

    /// Voiced time and segmentation, on waveforms shaped like speech in a
    /// room: syllables of very different loudness, short gaps and one
    /// longer pause inside a sentence, quiet before and after, and a
    /// little room noise under all of it.
    private static func sound() {
        var seed:UInt64=0x9E3779B97F4A7C15
        func hiss(_ seconds:Double,_ level:Float = 0.0006)->[Float] {
            (0..<Int(seconds*16000)).map{ _ in
                seed=seed &* 6364136223846793005 &+ 1442695040888963407
                return (Float(seed >> 40)/Float(1 << 24)-0.5)*3.4641*level
            }
        }
        func syllable(_ seconds:Double,_ level:Float)->[Float] {
            zip(hiss(seconds),0..<Int(seconds*16000)).map{$0+Float(sin(Double($1)*0.11))*level*1.4142}
        }
        // (seconds of voice, its RMS, seconds of gap after it)
        let shape:[(Double,Float,Double)]=[(0.22,0.030,0.08),(0.30,0.012,0.12),(0.18,0.050,0.35),(0.26,0.011,0.10),(0.35,0.020,0.60),
                                           (0.20,0.010,0.09),(0.28,0.045,0.15),(0.24,0.012,0.10),(0.32,0.025,0)]
        func sentence(_ scale:Float = 1)->[Float] {shape.flatMap{syllable($0.0,$0.1*scale)+hiss($0.2)}}
        let spoken=shape.reduce(0){$0+$1.0}, whole=shape.reduce(0){$0+$1.0+$1.2}
        func feed(_ cutter:inout VoiceSegmenter,_ samples:[Float])->[OwnerUtterance] {
            var out=[OwnerUtterance]()
            var i=0
            while i < samples.count {
                out += cutter.feed(Array(samples[i..<min(samples.count,i+1024)]))
                i += 1024
            }
            return out
        }

        // The measure is the verifier's: frames of 25 ms every 10 ms,
        // voiced at 15 % of the 95th percentile and never below 0.003.
        // It is voiced time, not length.
        precondition(VoiceMeasure.window == 400 && VoiceMeasure.hop == 160 && VoiceMeasure.least == 0.003 && VoiceMeasure.share == 0.15)
        let tone=(0..<32000).map{Float(sin(Double($0)*0.09))*0.3}
        let padded=VoiceFrames(rate:16000,samples:tone+[Float](repeating:0,count:32000))
        precondition(padded.seconds == 4 && abs(VoiceMeasure.voiced(padded)-2) < 0.06)
        precondition(VoiceMeasure.voiced(VoiceFrames(rate:16000,samples:[Float](repeating:0,count:32000))) == 0)
        precondition(VoiceMeasure.voiced(VoiceFrames(rate:16000,samples:hiss(3,0.001))) == 0)
        precondition(VoiceMeasure.voiced(VoiceFrames(rate:16000,samples:tone+[.nan])) == 0)
        precondition(VoiceMeasure.voiced(VoiceFrames(rate:8000,samples:tone)) == 0)
        let exact=VoiceMeasure.voiced(VoiceFrames(rate:16000,samples:sentence()))
        precondition(abs(exact-spoken) < 0.35 && exact >= SpeakerRule.enrolVoiced && exact < whole-1)

        // One sentence is one utterance: the soft syllables stay in, the
        // 0.6 s pause does not cut it, a little of the quiet before and
        // after is kept, and its voiced time is what the measure says.
        var cutter=VoiceSegmenter(longest:20)
        let first=feed(&cutter,hiss(1)+sentence()+hiss(1.2))
        precondition(first.count == 1)
        precondition(first[0].start > 0.5 && first[0].start < 0.75 && first[0].frames.seconds > whole+0.5 && first[0].frames.seconds < whole+0.9)
        precondition(abs(first[0].voiced-spoken) < 0.35 && first[0].voiced == VoiceMeasure.voiced(first[0].frames))
        precondition(first[0].voiced >= SpeakerRule.enrolVoiced && first[0].voiced < first[0].frames.seconds-1.5)
        precondition(first[0].frames.rate == 16000 && first[0].frames.samples.allSatisfy{$0.isFinite && abs($0) <= 1})
        // A quieter speaker after a pause of a second: a second utterance, still whole.
        let next=feed(&cutter,sentence(0.5)+hiss(1.2))
        precondition(next.count == 1 && abs(next[0].voiced-spoken) < 0.35 && next[0].voiced >= SpeakerRule.enrolVoiced)
        // Two sentences with a second between them are two utterances.
        let pair=feed(&cutter,sentence()+hiss(1)+sentence(0.7)+hiss(1.2))
        precondition(pair.count == 2 && pair.allSatisfy{abs($0.voiced-spoken) < 0.35})
        // A short phrase is handed over as short: the filter will refuse it.
        let brief=feed(&cutter,syllable(0.6,0.03)+hiss(1.2))
        precondition(brief.count == 1 && brief[0].voiced < SpeakerRule.checkVoiced && brief[0].voiced > 0.4)
        // The room alone, a click, and values that are not sound: nothing.
        precondition(feed(&cutter,hiss(5)).isEmpty)
        precondition(feed(&cutter,syllable(0.02,0.2)+hiss(1.2)).isEmpty)
        precondition(feed(&cutter,[0.2,.infinity,0.2]+hiss(1.2)).isEmpty)
        // A loud hum with no pause in it is the room, not a person: it is
        // not handed over, and a sentence after it is still heard whole.
        precondition(feed(&cutter,hiss(25,0.02)+hiss(1.2)).isEmpty)
        let after=feed(&cutter,sentence()+hiss(1.2))
        precondition(after.count == 1 && abs(after[0].voiced-spoken) < 0.35)
        // Speech that does not stop is cut at the cap, and goes on after it.
        var capped=VoiceSegmenter(longest:10)
        let long=feed(&capped,hiss(0.6)+(0..<30).flatMap{ _ in syllable(0.3,0.03)+hiss(0.2)}+hiss(1.2))
        precondition(long.count == 2 && long[0].frames.seconds <= 10.01 && long[1].frames.seconds < 6.5)
    }

    // MARK: The filter, the store and a call

    static func controller() async {
        // Until the store has answered, nothing is known and nothing opens.
        let lab=Stage()
        let filter=lab.filter
        precondition(filter.standing == .checking && filter.blocking && !filter.protecting)
        await filter.settle()
        // Nothing stored and nothing asked for: an ordinary call.
        precondition(filter.standing == .none && !filter.protecting && !filter.blocking && filter.setup == nil)
        // Opening the panel collects nothing. Closing it leaves nothing.
        filter.present()
        precondition(filter.setup == .notice && lab.starts == 0 && lab.wires.isEmpty && lab.vault.raw == nil)
        filter.abandon()
        precondition(filter.setup == nil && lab.starts == 0)
        // "开始登记" is the only way a microphone opens. A clip without
        // enough voice in it never reaches the verifier, however long it
        // lasts; one the verifier rejects counts as a try.
        filter.present()
        await filter.begin()
        precondition(filter.setup == .reading(0) && lab.open.count == 1 && lab.wires.count == 1 && filter.capturing)
        lab.say(voice(4.0,voiced:1.2));await filter.drain()
        precondition(filter.setup == .reading(0) && filter.used == 1 && filter.taken == 0 && lab.enrolls == 0 && filter.hint.contains("太短"))
        lab.say(voice(owner:false));await filter.drain()
        precondition(filter.setup == .reading(0) && filter.used == 2 && filter.taken == 0 && lab.enrolls == 1)
        lab.say(voice());await filter.drain()
        precondition(filter.setup == .reading(1) && filter.taken == 1 && filter.used == 3)
        // Cancelled half-way: microphone closed, child ended, nothing kept.
        filter.abandon()
        precondition(filter.setup == nil && lab.open.isEmpty && lab.wires[0].ended && lab.vault.raw == nil && filter.standing == .none)
        lab.ears.last?.say(voice())
        precondition(filter.taken == 0 && filter.setup == nil)
        // Three clips, one after the other with nothing to click: the
        // microphone closes by itself, and still nothing is stored.
        filter.present();await filter.begin()
        for step in 1...3 {
            lab.say(voice());await filter.drain()
            precondition(filter.taken == step,String(step))
        }
        precondition(filter.setup == .review && lab.open.isEmpty && lab.vault.raw == nil && filter.standing == .none && !lab.marker.required)
        // Leaving without saving: harmless.
        filter.abandon()
        precondition(filter.setup == nil && lab.vault.raw == nil && filter.standing == .none)
        // The store refuses: nothing is enabled, and nothing is half-stored.
        filter.present();await filter.begin()
        for _ in 1...3 {lab.say(voice());await filter.drain()}
        lab.vault.fail(save:true)
        await filter.save()
        precondition(filter.standing == .none && lab.vault.raw == nil && !lab.marker.required && !filter.working)
        if case .failed=filter.setup {} else {preconditionFailure("save failure")}
        lab.vault.fail()
        filter.abandon()
        // "保存并启用": one record, exactly the centroid, the flag, and no microphone after.
        filter.present();await filter.begin()
        for _ in 1...3 {lab.say(voice());await filter.drain()}
        await filter.save()
        precondition(filter.standing == .on && filter.protecting && lab.marker.required && lab.open.isEmpty)
        precondition(OwnerRecord(encoded:lab.vault.raw ?? Data()) == OwnerRecord(centroid:Stage.centroid,enabled:true))
        if case .done=filter.setup {} else {preconditionFailure("saved")}
        filter.abandon()
        precondition(filter.standing == .on && lab.vault.raw != nil)

        await failures()
        await restart(lab)
        await arming()
        await serial()
        await closed()
    }

    /// The ways an enrolment ends without a record.
    private static func failures() async {
        func ended(_ lab:Stage,_ spot:String) {
            if case .failed=lab.filter.setup {} else {preconditionFailure(spot)}
            precondition(lab.open.isEmpty && lab.vault.raw == nil && lab.filter.standing == .none && lab.filter.taken == 0,spot)
            precondition(lab.wires.allSatisfy{$0.ended},spot)
        }
        // Five tries and not three good ones.
        var lab=Stage()
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        for _ in 1...5 {lab.say(voice(owner:false));await lab.filter.drain()}
        ended(lab,"five tries")
        // Nobody speaks.
        lab=Stage()
        await lab.filter.settle()
        lab.filter.patience = 20_000_000
        lab.filter.present();await lab.filter.begin()
        await until("silence"){lab.filter.setup != .reading(0)}
        ended(lab,"silence")
        // No permission: no microphone is ever started.
        lab=Stage();lab.micAllowed=false
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        ended(lab,"permission")
        precondition(lab.starts == 0 && lab.wires.isEmpty)
        // No verifier, a verifier that does not start, a microphone that does not start.
        lab=Stage();lab.wireMissing=true
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        ended(lab,"no verifier")
        lab=Stage();lab.failReady=true
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        ended(lab,"verifier start")
        lab=Stage();lab.micWorks=false
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        ended(lab,"microphone start")
        // The microphone breaks down in the middle.
        lab=Stage()
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        lab.say(voice());await lab.filter.drain()
        lab.open.last?.breakDown()
        ended(lab,"breakdown")
        // One sentence that its own pauses cut into three pieces, each too
        // short (1.22 s, 0.54 s and 1.14 s of voice): every piece is turned
        // away and none reaches the verifier, but together they are one
        // try. Three good sentences after them complete the enrolment
        // with four tries of the five.
        lab=Stage()
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        for voiced in [1.22,0.54,1.14] {
            lab.say(voice(2.0,voiced:voiced));await lab.filter.drain()
            precondition(lab.filter.setup == .reading(0) && lab.filter.used == 1 && lab.filter.taken == 0 && lab.enrolls == 0,String(voiced))
            precondition(lab.filter.hint.contains("太短"),String(voiced))
        }
        for step in 1...3 {
            lab.say(voice());await lab.filter.drain()
            precondition(lab.filter.taken == step && lab.filter.used == step+1 && lab.enrolls == step,String(step))
        }
        precondition(lab.filter.setup == .review && lab.open.isEmpty && lab.vault.raw == nil)
        lab.filter.abandon()
        // A good sentence ends the run of pieces: the next piece is a new
        // try, and the limit of five is the limit it was.
        lab=Stage()
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        for (seconds,tries) in [(0.6,1),(0.7,1),(2.2,2),(0.6,3),(0.5,3),(2.2,4),(0.8,5)] {
            precondition(lab.filter.capturing,String(tries))
            lab.say(voice(2.2,voiced:seconds));await lab.filter.drain()
            if tries < 5 {precondition(lab.filter.used == tries,String(tries))}
        }
        ended(lab,"pieces and five tries")
        precondition(lab.enrolls == 2)
        // Short sounds that never stop do not keep the microphone open:
        // one enrolment ends at its deadline, whatever is heard.
        lab=Stage()
        await lab.filter.settle()
        lab.filter.deadline = 80_000_000
        lab.filter.present();await lab.filter.begin()
        var rounds=0
        while lab.filter.capturing && rounds < 400 {
            lab.say(voice(1.0,voiced:0.5));await lab.filter.drain()
            try? await Task.sleep(nanoseconds:5_000_000)
            rounds += 1
        }
        ended(lab,"deadline")
        precondition(lab.enrolls == 0 && rounds > 1)
        // A centroid that is not a unit vector to within 1e-5 is not kept.
        lab=Stage();lab.badTemplate=true
        await lab.filter.settle()
        lab.filter.present();await lab.filter.begin()
        for _ in 1...3 {lab.say(voice());await lab.filter.drain()}
        ended(lab,"centroid")
        // The panel is closed while the verifier is still starting: the
        // microphone never opens and the late child is ended.
        lab=Stage()
        await lab.filter.settle()
        lab.holdReady=true
        lab.filter.present()
        let filter=lab.filter
        let beginning=Task {await filter.begin()}
        await until("enrolment parked"){lab.readyParked != nil}
        filter.abandon()
        lab.holdReady=false
        lab.releaseReady()
        await beginning.value
        precondition(filter.setup == nil && lab.starts == 0 && lab.open.isEmpty && lab.wires.allSatisfy{$0.ended})
    }

    /// The same store after a restart, and a call that goes through the filter.
    private static func restart(_ lab:Stage) async {
        let before=lab.vault.raw
        let filter=lab.make()
        precondition(filter.standing == .checking && filter.blocking)
        await filter.settle()
        precondition(filter.standing == .on && filter.protecting && filter.setup == nil)
        let call=Conversation(nil,synthetic:true,owner:filter)
        let reader=FakeReader()
        call.transcriber=reader
        call.warm()
        precondition(call.stage == .ready && lab.open.isEmpty)
        let restored=lab.restored
        call.start();await call.settle()
        precondition(call.stage == .listening && lab.open.count == 1 && lab.restored == restored+1)

        // Before any transcription: another voice, and a phrase without a
        // second of voice in it, never reach the recogniser, the
        // conversation or the wake word.
        let checks=lab.checks
        lab.say(voice(owner:false));await call.settle()
        precondition(call.refused == 1 && call.admitted == 0 && reader.asked == 0 && call.forwarded == 0 && call.turn == 0)
        precondition(lab.checks == checks+1 && !call.ownerNote.isEmpty && call.me.isEmpty)
        lab.say(voice(3.0,voiced:0.6));await call.settle()
        precondition(call.refused == 2 && reader.asked == 0 && lab.checks == checks+1 && call.ownerNote.contains("太短"))
        // The owner's sentence is transcribed once and goes on as usual.
        reader.lines=["帮我看看这个函数为什么会出错。"]
        lab.say(voice());await call.settle()
        precondition(call.admitted == 1 && reader.asked == 1 && call.forwarded == 1 && call.me.contains("这个函数") && call.ownerNote.isEmpty)
        // Commands stay local, as ever.
        reader.lines=["换成沉稳男声。"]
        lab.say(voice());await call.settle()
        precondition(call.tone == .zm_029 && call.forwarded == 1 && call.localCheck)
        // Standby: somebody else's "小K小K" wakes nothing; the owner's does.
        call.standby()
        reader.lines=["小K小K，接着说这个函数的事。"]
        lab.say(voice(owner:false));await call.settle()
        precondition(call.stage == .standby && reader.asked == 2 && call.forwarded == 1)
        lab.say(voice());await call.settle()
        precondition(call.stage == .listening && reader.asked == 3 && call.forwarded == 2 && call.me.contains("接着说"))
        reader.lines.removeAll()
        // The verifier fails: that utterance is dropped, the next one gets a fresh child.
        lab.failCheck=true
        lab.say(voice());await call.settle()
        precondition(call.forwarded == 2 && reader.asked == 3 && call.ownerNote.contains("没成功") && call.stage == .listening)
        lab.failCheck=false
        let children=lab.wires.count
        lab.say(voice());await call.settle()
        precondition(call.forwarded == 3 && reader.asked == 4 && lab.wires.count == children+1)
        // The recogniser fails after the verifier passed: nothing is sent.
        reader.failing=true
        lab.say(voice());await call.settle()
        precondition(call.forwarded == 3 && call.ownerNote.contains("转写"))
        reader.failing=false

        // An answer that comes back after a mute is old: no transcription, nothing sent.
        var asked=reader.asked
        lab.hold=true
        lab.say(voice())
        await until("parked"){lab.parked != nil}
        call.mute()
        precondition(call.stage == .muted && lab.open.isEmpty)
        lab.release();await pause()
        precondition(reader.asked == asked && call.forwarded == 3 && call.me.isEmpty)
        lab.hold=false
        // The same with a lock signal; the microphone then stays for the
        // wake word, and still nothing unverified gets through.
        call.start();await call.settle()
        precondition(call.stage == .listening && lab.open.count == 1)
        call.allowLockWake(true)
        lab.hold=true
        lab.say(voice())
        await until("parked again"){lab.parked != nil}
        call.away(.screenLocked)
        precondition(call.stage == .standby && call.guarded && lab.open.count == 1)
        lab.release();await pause()
        lab.hold=false
        precondition(reader.asked == asked && call.forwarded == 3)
        lab.say(voice(owner:false));await call.settle()
        precondition(call.stage == .standby && reader.asked == asked)
        call.away(.systemSleep)
        precondition(call.stage == .muted && lab.open.isEmpty)
        call.desk(open:true);call.confirmDesk(protectedDataAvailable:true);call.allowLockWake(false)
        // A broken microphone closes the call's ear and mutes it.
        call.start();await call.settle()
        lab.open.last?.breakDown()
        precondition(call.stage == .muted && lab.open.isEmpty)

        // The panel always mutes first, and no call is opened while the
        // panel is on the screen, at any step and from anywhere.
        call.start();await call.settle()
        precondition(call.stage == .listening)
        call.openOwnerSetup()
        precondition(call.stage == .muted && lab.open.isEmpty && filter.setup == .manage)
        asked=lab.starts
        call.start()
        precondition(call.stage == .muted && call.notice.contains("只听我说") && lab.starts == asked)
        // Pause: the record stays, calls are ordinary calls (which this run never opens).
        await filter.enable(false)
        precondition(filter.standing == .paused && !filter.protecting && !lab.marker.required)
        precondition(OwnerRecord(encoded:lab.vault.raw ?? Data())?.enabled == false)
        call.closeOwnerSetup()
        call.start();await call.settle()
        precondition(call.stage == .muted && lab.starts == asked)
        // Paused survives a restart; so does resuming.
        let paused=lab.make()
        await paused.settle()
        precondition(paused.standing == .paused)
        // A change the store does not confirm is not described as "nothing
        // changed": the store is read again and its answer is shown.
        call.openOwnerSetup()
        lab.vault.fail(save:true)
        await filter.enable(true)
        precondition(filter.standing == .paused && filter.hint.contains("重新读到"))
        lab.vault.fail()
        // The write landed and only the confirmation failed: it is on.
        lab.store.lie(true)
        await filter.enable(true)
        precondition(filter.standing == .on && lab.marker.required && OwnerRecord(encoded:lab.vault.raw ?? Data())?.enabled == true)
        lab.store.lie(false)
        // Enrolling again: the old record stays until a new one is saved.
        let kept=lab.vault.raw
        filter.reenrol()
        precondition(filter.setup == .notice)
        await call.beginOwnerEnrolment()
        precondition(filter.setup == .reading(0) && filter.busy)
        call.start()
        precondition(call.stage == .muted && call.notice.contains("只听我说"))
        lab.say(voice());await filter.drain()
        lab.say(voice());await filter.drain()
        // A lock signal in the middle throws the enrolment away.
        call.away(.screenLocked)
        precondition(filter.setup == nil && lab.open.isEmpty && lab.vault.raw == kept && filter.standing == .on)
        call.openOwnerSetup();filter.reenrol();await call.beginOwnerEnrolment()
        for _ in 1...3 {lab.say(voice());await filter.drain()}
        lab.vault.fail(save:true)
        await filter.save()
        precondition(lab.vault.raw == kept && filter.standing == .on)
        lab.vault.fail()
        call.closeOwnerSetup()
        // Delete: asked first, confirmed, checked; a failure changes nothing.
        call.openOwnerSetup()
        filter.askDelete()
        precondition(filter.setup == .confirmDelete)
        filter.keep()
        precondition(filter.setup == .manage && lab.vault.raw == kept)
        filter.askDelete()
        lab.vault.fail(remove:true)
        await filter.delete()
        precondition(filter.standing == .on && lab.vault.raw == kept && lab.marker.required)
        lab.vault.fail()
        call.closeOwnerSetup();call.openOwnerSetup()
        filter.askDelete()
        await filter.delete()
        precondition(filter.standing == .none && lab.vault.raw == nil && !lab.marker.required && before != nil)
        call.closeOwnerSetup()
        // Hang-up ends the children and leaves the store as it is. A
        // hang-up of a call that has already ended still throws an
        // enrolment away and closes its microphone.
        call.finish()
        precondition(call.stage == .done && lab.wires.allSatisfy{$0.ended} && lab.open.isEmpty)
        filter.present();await filter.begin()
        precondition(filter.capturing && lab.open.count == 1)
        call.finish()
        precondition(filter.setup == nil && lab.open.isEmpty && lab.wires.allSatisfy{$0.ended} && lab.vault.raw == nil)
    }

    /// A verifier that is slow to start, and a call that does not wait for it.
    private static func arming() async {
        let lab=Stage()
        lab.keep()
        let filter=lab.filter
        await filter.settle()
        precondition(filter.standing == .on)
        /// True when the microphone was opened.
        func open() async -> Bool {
            do {
                try await filter.open(level:{ _ in },onUtterance:{ _ in },onError:{ _ in })
                return true
            } catch {return false}
        }
        // Opening, hang-up, the opening cancelled, and only then the
        // verifier is ready: the child is ended by the hang-up itself, and
        // afterwards there is no microphone, no template handed over, and
        // no child alive.
        lab.holdReady=true
        let first=Task {await open()}
        await until("ready parked"){lab.readyParked != nil}
        filter.rest()
        first.cancel()
        precondition(lab.wires.count == 1 && lab.wires[0].ended && lab.starts == 0)
        lab.holdReady=false
        lab.releaseReady()
        var opened=await first.value
        await pause()
        precondition(!opened && lab.starts == 0 && lab.open.isEmpty && lab.restored == 0 && lab.wires.count == 1 && lab.wires[0].ended)
        // A mute instead of a hang-up: no microphone either. The verifier
        // may stay for the next "继续对话"; a hang-up then ends it.
        lab.holdReady=true
        let second=Task {await open()}
        await until("ready parked again"){lab.readyParked != nil}
        filter.close()
        lab.holdReady=false
        lab.releaseReady()
        opened=await second.value
        precondition(!opened && lab.starts == 0 && lab.open.isEmpty)
        filter.rest()
        precondition(lab.wires.allSatisfy{$0.ended})
        // An old opening that is still waiting, and a new call beside it.
        // The new call gets its own child and its microphone; when the old
        // one finally answers, the new call is untouched.
        lab.holdReady=true
        let old=Task {await open()}
        await until("old parked"){lab.readyParked != nil}
        filter.rest()
        lab.holdReady=false
        opened=await open()
        precondition(opened && lab.open.count == 1 && lab.starts == 1)
        let current=lab.wires[lab.wires.count-1]
        lab.releaseReady()
        opened=await old.value
        await pause()
        precondition(!opened && lab.open.count == 1 && lab.starts == 1 && current.alive && !current.ended)
        precondition(lab.wires.filter{!$0.ended}.count == 1)
        var outcome=await filter.admit(voice())
        precondition(outcome == .passed)
        // An old check that fails late does not take the new call's child down.
        lab.hold=true
        let late=Task {await filter.admit(voice())}
        await until("check parked"){lab.parked != nil}
        filter.rest()
        lab.hold=false
        opened=await open()
        let fresh=lab.wires[lab.wires.count-1]
        lab.failCheck=true
        lab.release()
        outcome=await late.value
        precondition(outcome != .passed)
        lab.failCheck=false
        precondition(opened && fresh.alive && !fresh.ended && lab.open.count == 1)
        outcome=await filter.admit(voice())
        precondition(outcome == .passed)
        filter.rest()
        precondition(lab.open.isEmpty && lab.wires.allSatisfy{$0.ended})
    }

    /// One change to the store at a time, and nobody acts on the old
    /// answer while a change is under way.
    private static func serial() async {
        let lab=Stage()
        lab.keep()
        let filter=lab.filter
        await filter.settle()
        let call=Conversation(nil,synthetic:true,owner:filter)
        call.transcriber=FakeReader()
        call.warm()
        // A pause is on its way to the store. A second change is dropped,
        // a deletion cannot be asked for, and a call that is started now
        // waits: it does not open the filtered microphone on the old
        // answer, and this run never opens an ordinary one.
        call.openOwnerSetup()
        lab.store.stall()
        let pausing=Task {await filter.enable(false)}
        await until("pause parked"){lab.store.parked}
        precondition(filter.working && filter.blocking)
        await filter.enable(true)
        filter.askDelete()
        precondition(filter.setup == .manage && filter.working)
        call.closeOwnerSetup()
        call.start()
        precondition(call.stage == .connecting && lab.starts == 0)
        lab.store.release()
        await pausing.value
        await call.settle()
        precondition(filter.standing == .paused && !filter.working && call.stage == .ready && lab.starts == 0 && lab.wires.isEmpty)
        // Resuming is on its way: the call waits, and then is filtered.
        call.openOwnerSetup()
        lab.store.stall()
        let resuming=Task {await filter.enable(true)}
        await until("resume parked"){lab.store.parked}
        call.closeOwnerSetup()
        call.start()
        precondition(call.stage == .connecting && lab.starts == 0)
        lab.store.release()
        await resuming.value
        await call.settle()
        precondition(filter.standing == .on && call.stage == .listening && lab.open.count == 1)
        // The panel is closed while a deletion is on its way: the
        // deletion finishes, the panel stays closed, and the state is the
        // store's: nothing stored, so an ordinary call.
        call.openOwnerSetup()
        filter.askDelete()
        lab.store.stall()
        let deleting=Task {await filter.delete()}
        await until("delete parked"){lab.store.parked}
        call.closeOwnerSetup()
        precondition(filter.setup == nil && filter.blocking)
        lab.store.release()
        await deleting.value
        precondition(filter.standing == .none && filter.setup == nil && lab.vault.raw == nil && !lab.marker.required)
        // The same for a save: closed meanwhile, saved all the same, and on.
        filter.present();await filter.begin()
        for _ in 1...3 {lab.say(voice());await filter.drain()}
        lab.store.stall()
        let saving=Task {await filter.save()}
        await until("save parked"){lab.store.parked}
        filter.abandon()
        lab.store.release()
        await saving.value
        precondition(filter.standing == .on && filter.setup == nil && lab.vault.raw != nil && lab.marker.required && lab.open.isEmpty)
        // A write that fails, and a store that cannot be read afterwards:
        // nothing is assumed, and the filter is closed.
        filter.present()
        lab.vault.fail(load:true,save:true)
        await filter.enable(false)
        precondition(filter.standing == .blocked && filter.blocking && !filter.protecting)
        call.closeOwnerSetup()
        call.start();await call.settle()
        precondition(call.stage == .muted && call.notice.contains("没有开麦") && lab.open.isEmpty)
        // The explicit way back: read again.
        lab.vault.fail()
        call.openOwnerSetup()
        await filter.retry()
        precondition(filter.standing == .on && filter.hint.isEmpty)
        call.closeOwnerSetup()
        call.finish()
    }

    /// The store cannot be relied on: no microphone at all, rather than
    /// one that listens to everybody.
    private static func closed() async {
        // The filter was on and its record is missing, not valid, or unreadable.
        for kind in 0..<3 {
            let lab=Stage()
            lab.marker.required=true
            if kind == 1 {lab.vault.raw=Data("{}".utf8)}
            if kind == 2 {lab.vault.fail(load:true)}
            let filter=lab.filter
            await filter.settle()
            precondition(filter.standing == .blocked && filter.blocking && !filter.protecting && !filter.trouble.isEmpty,String(kind))
            let call=Conversation(nil,synthetic:true,owner:filter)
            call.transcriber=FakeReader()
            call.warm()
            call.start();await call.settle()
            precondition(call.stage == .muted && call.notice.contains("没有开麦") && lab.starts == 0 && lab.wires.isEmpty,String(kind))
            call.finish()
        }
        // The marker says nothing, and the store cannot be read or holds
        // something that is not a record: that is not a first launch.
        for kind in 1..<3 {
            let lab=Stage()
            if kind == 1 {lab.vault.raw=Data("not a record".utf8)}
            if kind == 2 {lab.vault.fail(load:true)}
            await lab.filter.settle()
            precondition(lab.filter.standing == .blocked && lab.filter.blocking,String(kind))
        }
        // Only "nothing stored, nothing asked for" is a first launch. A
        // call that is started before the store has answered waits for
        // it, and this run then stops short of any microphone.
        var lab=Stage()
        var call=Conversation(nil,synthetic:true,owner:lab.filter)
        call.warm()
        precondition(lab.filter.standing == .checking)
        call.start()
        precondition(call.stage == .connecting)
        await call.settle()
        precondition(lab.filter.standing == .none && call.stage == .ready && lab.starts == 0 && lab.ears.isEmpty && lab.wires.isEmpty)
        // Out of it by reading again once the store can be read.
        lab=Stage()
        lab.keep()
        lab.vault.fail(load:true)
        await lab.filter.settle()
        precondition(lab.filter.standing == .blocked)
        lab.filter.present()
        precondition(lab.filter.setup == .manage)
        await lab.filter.retry()
        precondition(lab.filter.standing == .blocked && lab.filter.hint.contains("读不到"))
        lab.vault.fail()
        await lab.filter.retry()
        precondition(lab.filter.standing == .on && lab.filter.protecting)
        // By enrolling again.
        lab=Stage()
        lab.marker.required=true
        await lab.filter.settle()
        lab.filter.present()
        lab.filter.reenrol();await lab.filter.begin()
        for _ in 1...3 {lab.say(voice());await lab.filter.drain()}
        await lab.filter.save()
        precondition(lab.filter.standing == .on)
        // Or by deleting what is there. Only a removal that the store
        // confirmed makes the call an ordinary one again.
        lab=Stage()
        lab.marker.required=true
        lab.vault.raw=Data("{}".utf8)
        await lab.filter.settle()
        call=Conversation(nil,synthetic:true,owner:lab.filter)
        call.warm()
        call.openOwnerSetup();lab.filter.askDelete()
        lab.vault.fail(remove:true)
        await lab.filter.delete()
        precondition(lab.filter.standing == .blocked && lab.vault.raw != nil)
        lab.vault.fail()
        call.closeOwnerSetup();call.openOwnerSetup();lab.filter.askDelete()
        await lab.filter.delete()
        precondition(lab.filter.standing == .none && lab.vault.raw == nil && !lab.marker.required)
        call.closeOwnerSetup()
        call.start();await call.settle()
        precondition(call.stage == .ready && lab.starts == 0)
    }

    // MARK: The setup in the call window

    /// From the notice to the review, on the window that is rendered.
    /// `capturing` is called while the enrolment's microphone is open.
    /// Leaves the panel at "三句都好了", with nothing stored yet.
    static func enrol(_ call:Conversation,_ stage:Stage,_ snap:(String) async -> Void,capturing:()->Void) async {
        precondition(call.owner.setup == .notice && stage.starts == 0 && stage.vault.raw == nil)
        await call.beginOwnerEnrolment()
        precondition(call.owner.setup == .reading(0) && call.owner.capturing && stage.open.count == 1 && call.stage == .muted)
        capturing()
        await snap("owner-reading")
        stage.say(voice(3.0,voiced:0.9));await call.owner.drain()
        stage.say(voice());await call.owner.drain()
        stage.say(voice());await call.owner.drain()
        precondition(call.owner.setup == .reading(2) && call.owner.taken == 2 && call.owner.used == 3)
        await snap("owner-progress")
        stage.say(voice());await call.owner.drain()
        precondition(call.owner.setup == .review && !call.owner.capturing && stage.open.isEmpty && stage.vault.raw == nil && !call.owner.protecting)
        await snap("owner-review")
    }

    /// A protected call on the rendered window, already connected: what
    /// is turned away, and what goes on.
    static func talk(_ call:Conversation,_ stage:Stage,_ snap:(String) async -> Void) async {
        let reader=FakeReader()
        call.transcriber=reader
        let sent=call.forwarded
        precondition(call.stage == .listening && call.owner.protecting && stage.open.count == 1)
        stage.say(voice(owner:false));await call.settle()
        precondition(call.forwarded == sent && reader.asked == 0 && !call.ownerNote.isEmpty)
        await snap("owner-listening")
        reader.lines=["先说说这个接口怎么设计。"]
        stage.say(voice());await call.settle()
        precondition(call.forwarded == sent+1 && reader.asked == 1 && call.me.contains("接口"))
        await snap("owner-admitted")
        call.transcriber=nil
    }
}
