import Foundation

/// "只听我说": an optional filter the user sets up themselves. With it on,
/// a call transcribes and passes on only the utterances that the local
/// verifier takes for the enrolled voice. It is a filter, not a proof of
/// who is speaking: it will sometimes be wrong, and it unlocks nothing.
///
/// What it keeps is one centroid in the local keychain (`OwnerVault`), and
/// one bit that says the filter was turned on (`OwnerMarker`). Nothing is
/// collected without the user reading the notice and pressing a button;
/// nothing is stored without a second, explicit "保存并启用"; and anything
/// short of that leaves no trace. Speech heard in a call is never used to
/// enrol.
///
/// All of its parts are handed in: the store, the marker, the verifier and
/// the microphone. The app hands in the real ones (`standard`); a synthetic
/// run hands in memory and stand-ins and reaches no keychain, microphone,
/// permission or disk.
@MainActor final class OwnerFilter: ObservableObject {
    enum Standing: Equatable {
        /// The store has not answered yet. Treated as closed until it has.
        case checking
        /// Never set up: calls are ordinary calls.
        case none
        case on
        /// Set up, and switched off by the user: calls are ordinary calls.
        case paused
        /// The store could not be read, holds something that is not a
        /// record, or holds nothing although the filter was on. No
        /// microphone is opened until a retry succeeds, or the user sets
        /// the filter up again or deletes what is there.
        case blocked
    }
    /// Where the setup panel is. Nil: the panel is closed.
    enum Step: Equatable {
        case notice
        case preparing
        /// Listening for the sentence with this index.
        case reading(Int)
        case judging(Int)
        /// Three clips are in and the centroid is held in memory, unsaved.
        case review
        case saving
        case done(String)
        case failed(String)
        case manage
        case confirmDelete
    }

    /// Examples only: three everyday sentences of four to six seconds. The
    /// user says whatever comes naturally; nothing has to be read out.
    static let prompts = ["今天我想和你聊一聊代码的事情，先从最简单的地方开始。",
                          "请帮我看看这个函数为什么会出错，然后告诉我怎么改。",
                          "我说话的时候，希望你只听我一个人的声音。"]
    /// Clips that may be tried in one enrolment, good and bad together.
    static let attempts = 5

    @Published private(set) var standing: Standing
    @Published private(set) var setup: Step?
    /// Clips accepted so far, and clips tried so far.
    @Published private(set) var taken = 0
    @Published private(set) var used = 0
    @Published private(set) var hint = ""
    @Published private(set) var level = 0.0
    /// Why the filter is closed, in a few words for the panel.
    @Published private(set) var trouble = ""

    /// How long a sentence is waited for before the enrolment gives up.
    var patience: UInt64 = 15_000_000_000
    /// How long one enrolment may keep its microphone open, whatever is
    /// heard: sound that never amounts to a sentence does not keep it alive.
    var deadline: UInt64 = 70_000_000_000

    private let vault: OwnerVault
    private let marker: OwnerMarker
    private let wire: @MainActor () -> SpeakerWire?
    private let ear: @MainActor () -> OwnerEar
    private let gate = OwnerGate(mode: .ownerOnly, verifier: nil)
    private var record: OwnerRecord?
    private var loading: Task<Void, Never>?
    /// One change to the store at a time. While one is under way nobody
    /// may act on what the filter says: the answer is about to change.
    private var job: Task<Void, Never>?
    /// Enrolment: its own child, its own microphone session, its own draft.
    private var generation = 0
    private var learner: SpeakerWire?
    private var booth: OwnerEar?
    private var draft: Data?
    private var work: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    /// The last clip was too short. One sentence broken up by its own
    /// pauses arrives as several such pieces, and they count as one try.
    private var burst = false
    /// A call: a child restored from the record, and the call's microphone.
    private var checker: SpeakerWire?
    private var arming: Task<Void, Error>?
    /// Which arming is the current one. A child whose arming is no longer
    /// current is ended, never installed.
    private var armed = 0
    /// The child that is being started and is not installed yet. A hang-up
    /// ends it there and then, without waiting for it to become ready.
    private var starting: SpeakerWire?
    private var room: OwnerEar?
    private var hearing = false
    /// One opening of the call's microphone. `close` ends it: what was
    /// started under an earlier number may not open a microphone any more.
    private var session = 0

    init(vault: OwnerVault, marker: OwnerMarker, wire: @escaping @MainActor () -> SpeakerWire?,
         ear: @escaping @MainActor () -> OwnerEar) {
        self.vault = vault
        self.marker = marker
        self.wire = wire
        self.ear = ear
        // Until the store has answered, nothing is known. The marker alone
        // is no reason to treat the app as never set up.
        standing = .checking
        gate.verifier = { [weak self] frames in
            guard let self else { return .notEnrolled }
            return try await self.verify(frames)
        }
        loading = Task { [weak self] in await self?.reload() }
    }

    /// The app's own: the local keychain, the preference bit, the bundled
    /// verifier and the real microphone.
    static func standard() -> OwnerFilter {
        OwnerFilter(vault: KeychainVault(), marker: DefaultsMarker(),
                    wire: { SpeakerProcess.Launch.standard().map { SpeakerProcess($0) } },
                    ear: { OwnerMic() })
    }
    /// Memory only, no verifier and no microphone: a synthetic run that
    /// does not exercise the filter.
    static func detached() -> OwnerFilter {
        OwnerFilter(vault: MemoryVault(), marker: MemoryMarker(), wire: { nil }, ear: { DeafEar() })
    }

    // MARK: What a call asks

    /// Only what passes the verifier may be transcribed.
    var protecting: Bool { standing == .on }
    /// No microphone may be opened: not filtered, and not unfiltered. That
    /// holds while the store has not answered, while a change to it is
    /// under way, and while what it holds cannot be read.
    var blocking: Bool { standing == .blocked || standing == .checking || job != nil }
    /// The setup is using, or about to use, the microphone or the store.
    var busy: Bool {
        switch setup {
        case .preparing, .reading, .judging, .review, .saving: return true
        default: return false
        }
    }
    /// The enrolment microphone is open.
    var capturing: Bool {
        switch setup {
        case .reading, .judging: return true
        default: return false
        }
    }
    var enrolled: Bool { record != nil }
    /// A change to the store is under way.
    var working: Bool { job != nil }

    /// Waits until the store has answered and no change to it is under way.
    func settle() async {
        await loading?.value
        await job?.value
    }
    /// Waits for whatever the setup is doing right now.
    func drain() async { await work?.value }

    func permitted() async -> Bool {
        if room == nil { room = ear() }
        return await room?.permitted() ?? false
    }

    /// Starts the verifier with the stored record, then the microphone.
    /// Throws without opening anything when either cannot be had, and
    /// also when the call was closed while the verifier was starting: a
    /// `close` or `rest` in between means no microphone, however late the
    /// verifier turns up.
    func open(level: @escaping (Double) -> Void, onUtterance: @escaping (OwnerUtterance) -> Void,
              onError: @escaping (String) -> Void) async throws {
        guard standing == .on, job == nil, setup == nil, let record else {
            throw MindFailure.message("「只听我说」现在不可用，麦克风没有打开。")
        }
        session += 1
        let mine = session
        do { try await arm(record) } catch {
            guard mine == session, !Task.isCancelled else { throw CancellationError() }
            throw MindFailure.message("声纹组件没能启动，麦克风没有打开。可在「只听我说」里暂停筛选后再接通。")
        }
        guard mine == session, !Task.isCancelled, standing == .on, job == nil, setup == nil,
              self.record == record, checker != nil else { throw CancellationError() }
        let mic = room ?? ear()
        room = mic
        try mic.start(longest: 20, onUtterance: onUtterance, level: level, onError: onError)
        hearing = true
    }

    /// Closes the call's microphone and ends its session. Every answer
    /// still on its way is old, and an opening still on its way stops
    /// short of the microphone.
    func close() {
        session += 1
        room?.stop()
        hearing = false
        gate.renew()
    }

    /// Hang-up: the microphone, the child that held the record, and a
    /// child that was still being started for it.
    func rest() {
        close()
        disarm()
    }

    /// One utterance, before anything else may look at it. Its voiced
    /// time is measured here, by the verifier's rule, from the samples.
    func admit(_ sound: OwnerUtterance) async -> OwnerGate.Outcome {
        guard standing == .on, job == nil else { return .refused(.notEnrolled) }
        guard sound.frames.rate == SpeakerRule.rate, sound.frames.seconds <= SpeakerRule.longest,
              VoiceMeasure.voiced(sound.frames) >= SpeakerRule.checkVoiced else { return .refused(.tooShort) }
        return await gate.admit(sound.frames)
    }

    private func verify(_ frames: VoiceFrames) async throws -> OwnerVerdict {
        guard standing == .on, let record else { return .notEnrolled }
        let mine = session
        // After a failure the next utterance gets a fresh child.
        try await arm(record)
        guard mine == session, let used = checker else { throw WireFailure.closed }
        do {
            return try await used.check(frames) ? .owner : .other
        } catch {
            // Only the child that failed goes. If a newer call has its own
            // by now, an old answer does not take that one down.
            if checker === used {
                used.end()
                checker = nil
            }
            throw error
        }
    }

    /// Starts a child and gives it the record. The child is installed
    /// only if this arming is still the current one and the record is
    /// still the one it was given; otherwise it is ended. It gets the
    /// record only after it is ready and still wanted.
    private func arm(_ record: OwnerRecord) async throws {
        if checker != nil { return }
        if let arming { return try await arming.value }
        armed += 1
        let mine = armed
        let task = Task<Void, Error> { [weak self] in
            // Given up before it began: no child is started at all.
            guard let self, mine == self.armed else { throw WireFailure.closed }
            guard let child = self.wire() else {
                self.arming = nil
                throw WireFailure.missing
            }
            self.starting = child
            do {
                try await child.ready()
                guard mine == self.armed, self.standing == .on, self.record == record else { throw WireFailure.closed }
                guard try await child.restore(record.centroid) else { throw WireFailure.malformed }
                guard mine == self.armed, self.standing == .on, self.record == record, self.checker == nil else {
                    throw WireFailure.closed
                }
            } catch {
                child.end()
                if mine == self.armed {
                    self.arming = nil
                    self.starting = nil
                }
                throw error
            }
            self.checker = child
            self.starting = nil
            self.arming = nil
        }
        arming = task
        try await task.value
    }

    /// No verifier for a call: the one that is installed, and the one that
    /// is still on its way.
    private func disarm() {
        armed += 1
        arming?.cancel()
        arming = nil
        starting?.end()
        starting = nil
        checker?.end()
        checker = nil
    }
    /// The record changed: the old child goes, and no answer of its counts.
    private func turnOver() {
        disarm()
        gate.renew()
    }

    // MARK: The store

    /// Reads the store and takes its word. Only "nothing is stored, and
    /// nothing was asked for" is an app that was never set up. A record
    /// that cannot be read, is not valid, or is missing although the
    /// filter was on, closes the filter instead of opening the call.
    private func reload() async {
        standing = .checking
        let vault = self.vault
        let found = await Task.detached { Result { try vault.load() } }.value
        switch found {
        case .success(let stored?):
            record = stored
            standing = stored.enabled ? .on : .paused
            marker.required = stored.enabled
            trouble = ""
        case .success(nil):
            record = nil
            standing = marker.required ? .blocked : .none
            trouble = marker.required ? "筛选是开着的，但保存的声音特征不在了。" : ""
        case .failure(let failure):
            record = nil
            standing = .blocked
            trouble = failure as? VaultFailure == .corrupt ? "钥匙串里的记录不是有效的声音特征。" : "现在读不了这台 Mac 的钥匙串。"
        }
    }

    /// One change to the store at a time; a second request while one is
    /// under way is dropped. `settle` waits for it.
    private func operate(_ body: @escaping @MainActor () async -> Void) async {
        guard job == nil else { return }
        // Cleared by the task itself, so that whoever waited for it finds
        // the filter free the moment it is done.
        let task = Task { [weak self] in
            await body()
            self?.job = nil
        }
        job = task
        await task.value
    }

    /// Writes a record. When the store does not confirm it, nothing is
    /// assumed either way: the store is read again, and what it says then
    /// is the state. True only if `next` is what the store holds.
    private func write(_ next: OwnerRecord) async -> Bool {
        let vault = self.vault
        if await Task.detached(operation: { (try? vault.save(next)) != nil }).value { return true }
        await reload()
        return record == next
    }

    // MARK: The setup panel

    /// Opens the panel. Nothing is captured by opening it.
    func present() {
        guard setup == nil else { return }
        hint = ""
        setup = standing == .none ? .notice : .manage
    }

    /// From the management view: enrol again. The record that is there
    /// stays as it is until a new one has been saved.
    func reenrol() {
        guard setup == .manage, standing != .checking else { return }
        hint = ""
        setup = .notice
    }

    /// "开始登记", after the notice. The only way a microphone is opened
    /// for enrolment, and never beside a call's.
    func begin() async {
        guard setup == .notice, job == nil, standing != .checking else { return }
        guard !hearing else {
            hint = "请先把当前通话静音，再开始登记。"
            return
        }
        generation += 1
        let run = generation
        taken = 0
        used = 0
        burst = false
        hint = ""
        draft = nil
        setup = .preparing
        let mic = ear()
        booth = mic
        guard await mic.permitted() else {
            if run == generation { fail("麦克风没有被允许，登记没有开始。可在「隐私与安全性 → 麦克风」里允许随声·对话。") }
            return
        }
        guard run == generation else { return }
        guard let child = wire() else {
            fail("缺少本机声纹组件。请按安装说明准备「只听我说」，再开始登记。")
            return
        }
        learner = child
        do { try await child.ready() } catch {
            if run == generation { fail("声纹组件没能启动，登记没有开始。") } else { child.end() }
            return
        }
        guard run == generation else { child.end(); return }
        do {
            try mic.start(longest: 10, onUtterance: { [weak self] sound in self?.heard(sound, run) },
                          level: { [weak self] value in
                              guard let self, run == self.generation else { return }
                              self.level = value
                          },
                          onError: { [weak self] why in
                              guard let self, run == self.generation else { return }
                              self.fail(why + "登记已取消，什么都没有保存。")
                          })
        } catch {
            fail(((error as? MindFailure)?.errorDescription ?? "无法启动麦克风。") + "登记没有开始。")
            return
        }
        setup = .reading(0)
        wait(run)
        let longest = deadline
        limit = Task { [weak self] in
            try? await Task.sleep(nanoseconds: longest)
            guard !Task.isCancelled, let self, run == self.generation, self.capturing else { return }
            self.fail("这次登记用时太久，已取消，什么都没有保存。找个安静的地方再试一次。")
        }
    }

    /// One clip from the enrolment microphone. While it is being judged,
    /// later clips are ignored.
    private func heard(_ sound: OwnerUtterance, _ run: Int) {
        guard run == generation, case .reading(let index) = setup else { return }
        clock?.cancel()
        setup = .judging(index)
        work = Task { [weak self] in await self?.judge(sound, run) }
    }

    private func judge(_ sound: OwnerUtterance, _ run: Int) async {
        guard run == generation else { return }
        // Voiced time by the verifier's rule, from the samples themselves.
        let long = VoiceMeasure.voiced(sound.frames) >= SpeakerRule.enrolVoiced
        // A try is a clip of usable length, or a run of pieces that are
        // too short: the pieces after the first cost nothing more. Each
        // piece is still turned away by itself; none is joined to another
        // and none reaches the verifier.
        if long || !burst { used += 1 }
        burst = !long
        var answer = Enrolment.reject(taken)
        if long, let child = learner {
            do { answer = try await child.enroll(sound.frames) } catch {
                if run == generation { fail("声纹组件中断了。登记已取消，什么都没有保存。") }
                return
            }
        }
        guard run == generation else { return }
        switch answer {
        case .collecting(let count) where count == taken + 1 && count < 3:
            taken = count
            hint = "这句可以。停一下，接着说下一句。"
        case .enrolled where taken == 2:
            taken = 3
        case .reject:
            hint = long ? "这句不够清楚。换一句再说，周围安静一点更好。" : "太短了，可能被停顿切开。请连着说一整句，4 到 6 秒。"
        default:
            fail("声纹组件的回答不对。登记已取消，什么都没有保存。")
            return
        }
        if taken == 3 {
            await finishReading(run)
        } else if used >= Self.attempts {
            fail("试了五次还不够清楚。换个安静的地方再来，这次什么都没有保存。")
        } else {
            setup = .reading(taken)
            wait(run)
        }
    }

    /// Three clips are in: the microphone goes first, then the centroid is
    /// taken from the child, which is not needed after that.
    private func finishReading(_ run: Int) async {
        limit?.cancel()
        limit = nil
        booth?.stop()
        booth = nil
        level = 0
        guard let child = learner else { fail("登记没有完成，什么都没有保存。"); return }
        do {
            let centroid = try await child.export()
            guard run == generation else { return }
            // Exactly one unit centroid, whoever the child is.
            guard OwnerRecord.unit(centroid) else { throw WireFailure.malformed }
            draft = centroid
        } catch {
            if run == generation { fail("没能取得声音特征。登记已取消，什么都没有保存。") }
            return
        }
        child.end()
        learner = nil
        hint = ""
        setup = .review
    }

    /// Nobody spoke: give up rather than keep a microphone open.
    private func wait(_ run: Int) {
        clock?.cancel()
        let limit = patience
        clock = Task { [weak self] in
            try? await Task.sleep(nanoseconds: limit)
            guard !Task.isCancelled, let self, run == self.generation, case .reading = self.setup else { return }
            self.fail("一直没有听到声音，登记已取消，什么都没有保存。")
        }
    }

    /// "保存并启用": the one step that stores anything. If the store does
    /// not confirm the write, the state is whatever a fresh read finds:
    /// nothing is claimed about it here.
    func save() async {
        guard setup == .review, job == nil, let draft, let fresh = OwnerRecord(centroid: draft, enabled: true) else { return }
        generation += 1
        let run = generation
        setup = .saving
        await operate { [self] in
            let kept = await self.write(fresh)
            self.draft = nil
            if kept {
                self.turnOver()
                self.record = fresh
                self.marker.required = true
                self.standing = .on
                self.trouble = ""
            }
            // The panel was closed meanwhile: the state above is the truth,
            // and the panel stays closed.
            guard run == self.generation else { return }
            self.setup = kept ? Step.done("已保存并启用。之后只把像你的声音转成文字。麦克风现在是关着的。")
                              : Step.failed("没能确认已存进钥匙串。已重新读取，当前状态见「只听我说」。")
        }
    }

    /// Pause or resume, from the management view. The record stays.
    func enable(_ on: Bool) async {
        guard setup == .manage, job == nil, let now = record, now.enabled != on,
              let next = OwnerRecord(centroid: now.centroid, enabled: on) else { return }
        await operate { [self] in
            guard await self.write(next) else {
                self.hint = "没能确认钥匙串里的更改。上面是重新读到的状态。"
                return
            }
            self.turnOver()
            self.record = next
            self.marker.required = on
            self.standing = on ? .on : .paused
            self.hint = on ? "已恢复筛选。" : "已暂停筛选，之后按普通方式听。"
        }
    }

    /// The filter is closed because the store could not be read: read it
    /// again. Whatever it says then is the state.
    func retry() async {
        guard setup == .manage, standing == .blocked, job == nil else { return }
        await operate { [self] in
            await self.reload()
            self.hint = self.standing == .blocked ? "还是读不到。" : ""
        }
    }

    func askDelete() {
        guard setup == .manage, standing != .checking, job == nil else { return }
        setup = .confirmDelete
    }
    func keep() {
        guard setup == .confirmDelete else { return }
        setup = .manage
    }

    /// After the confirmation: remove this app's one record and make sure
    /// it is gone. Only a removal that the store confirmed counts as off;
    /// otherwise the store is read again and its answer is the state.
    func delete() async {
        guard setup == .confirmDelete, job == nil else { return }
        generation += 1
        let run = generation
        setup = .saving
        await operate { [self] in
            let vault = self.vault
            let gone = await Task.detached(operation: { (try? vault.remove()) != nil }).value
            if gone {
                self.turnOver()
                self.record = nil
                self.marker.required = false
                self.standing = .none
                self.trouble = ""
            } else {
                await self.reload()
            }
            guard run == self.generation else { return }
            self.setup = gone ? Step.done("已删除这台 Mac 上保存的声音特征，恢复为普通聆听。")
                              : Step.failed("没能确认删除。已重新读取，当前状态见「只听我说」。")
        }
    }

    /// Cancel, close, lock, hang-up, a lost session: whatever was being
    /// collected is thrown away and the panel closes. A record that was
    /// already saved is not touched.
    func abandon() {
        guard setup != nil else { return }
        discard()
        setup = nil
        hint = ""
    }

    private func fail(_ why: String) {
        discard()
        setup = .failed(why)
    }

    private func discard() {
        generation += 1
        clock?.cancel()
        clock = nil
        limit?.cancel()
        limit = nil
        burst = false
        booth?.stop()
        booth = nil
        learner?.end()
        learner = nil
        draft = nil
        taken = 0
        used = 0
        level = 0
    }
}
