import AVFoundation
import Foundation

/// One stretch of sound that the segmenter closed: mono, 16 kHz, finite,
/// within [-1, 1]. Times are seconds since the capture started.
struct OwnerUtterance: Sendable {
    let frames: VoiceFrames
    let start: Double
    let end: Double
    /// The segmenter's own reading of how much of it is voiced. The filter
    /// measures again and relies on its own number, not on this one.
    let voiced: Double
}

/// How much of a clip is voiced, measured the way the verifier measures
/// it: the RMS of 25 ms frames every 10 ms, and a frame counts as voiced
/// when it reaches 15 % of the clip's 95th percentile, and never less than
/// 0.003. A clip whose 95th percentile is itself below 0.003 has no voice
/// in it. The result is voiced time, which is not the clip's duration.
enum VoiceMeasure {
    static let window = 400
    static let hop = 160
    static let least: Float = 0.003
    static let share: Float = 0.15

    struct Reading {
        /// Seconds of voiced frames.
        let voiced: Double
        let p95: Float
        let middle: Float
        /// The level hardly moves from start to end: a hum, not a voice.
        let flat: Bool
    }

    /// The RMS of every frame. Empty when the clip is shorter than a frame
    /// or holds a value that is not a number.
    static func levels(_ samples: [Float]) -> [Float] {
        guard samples.count >= window else { return [] }
        var sums = [Double](repeating: 0, count: samples.count + 1)
        for (index, value) in samples.enumerated() {
            guard value.isFinite else { return [] }
            sums[index + 1] = sums[index] + Double(value) * Double(value)
        }
        return stride(from: 0, through: samples.count - window, by: hop).map {
            Float(((sums[$0 + window] - sums[$0]) / Double(window)).squareRoot())
        }
    }

    /// Linear interpolation between the two nearest ranks.
    static func percentile(_ values: [Float], _ part: Double) -> Float {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let place = part * Double(sorted.count - 1)
        let low = Int(place.rounded(.down)), high = min(sorted.count - 1, low + 1)
        return sorted[low] + (sorted[high] - sorted[low]) * Float(place - Double(low))
    }

    static func read(_ samples: [Float]) -> Reading {
        let all = levels(samples)
        let p95 = percentile(all, 0.95)
        guard p95 >= least else { return Reading(voiced: 0, p95: p95, middle: percentile(all, 0.5), flat: false) }
        let line = max(least, share * p95)
        let count = all.reduce(0) { $1 >= line ? $0 + 1 : $0 }
        let long = all.count >= 2 * SpeakerRule.rate / hop
        return Reading(voiced: Double(count * hop) / Double(SpeakerRule.rate), p95: p95, middle: percentile(all, 0.5),
                       flat: long && p95 < 2.5 * percentile(all, 0.1))
    }

    /// Voiced seconds of a clip at the verifier's rate; zero for any other.
    static func voiced(_ frames: VoiceFrames) -> Double {
        frames.rate == SpeakerRule.rate ? read(frames.samples).voiced : 0
    }
}

/// Cuts a stream of samples into utterances as they arrive. It opens on a
/// level that stands clear of the room's own noise, keeps a little sound
/// from before that so a quiet first syllable is not lost, and closes only
/// after a real pause: while it is open, "still speaking" is judged
/// against the loudest part of this utterance so far, so soft syllables
/// and the short pauses between phrases do not cut it. The noise estimate
/// only moves while nothing is open, and never follows a voice upwards.
///
/// What it hands over is measured once more with `VoiceMeasure`, the rule
/// the verifier uses. A level that hardly moves for two seconds is the
/// room: it is dropped rather than handed over. It holds one utterance at
/// most, never looks at what is said, and keeps nothing once an utterance
/// is handed over.
struct VoiceSegmenter {
    static let rate = SpeakerRule.rate
    private let hop = VoiceMeasure.hop
    private let window = VoiceMeasure.window
    /// Kept from before the voice, and after it: 0.4 s and 0.3 s.
    private let lead = 40
    private let tail = 30
    private let hang: Int
    private let longest: Int
    private var floor: Float = 0.001
    private var rest = [Float]()
    private var recent = [Float]()
    private var before = [Float]()
    private var body = [Float]()
    private var levels = [Float]()
    private var top: Float = 0
    private var open = false
    private var onset = 0, quiet = 0
    private var clock = 0, opened = 0

    /// `longest`: an utterance is cut at this many seconds. `hang`: this
    /// much silence ends it.
    init(longest: Double, hang: Double = 0.8) {
        self.longest = Int(min(SpeakerRule.longest, max(2, longest)) * Double(Self.rate))
        self.hang = max(30, Int(hang * Double(Self.rate)) / VoiceMeasure.hop)
    }

    mutating func feed(_ block: [Float]) -> [OwnerUtterance] {
        // A block with a value that is not a number is not sound. It is
        // dropped together with whatever was being collected.
        guard block.allSatisfy({ $0.isFinite }) else {
            clock += block.count
            reset()
            return []
        }
        var done = [OwnerUtterance]()
        rest.append(contentsOf: block)
        var at = 0
        while rest.count - at >= hop {
            if let sound = step(rest[at..<at + hop]) { done.append(sound) }
            at += hop
        }
        rest.removeFirst(at)
        return done
    }

    mutating func reset() {
        rest.removeAll()
        recent.removeAll()
        before.removeAll()
        shut()
    }

    private mutating func shut() {
        body = []
        levels = []
        open = false
        onset = 0
        quiet = 0
        top = 0
    }

    private mutating func step(_ piece: ArraySlice<Float>) -> OwnerUtterance? {
        clock += hop
        let bounded = piece.map { min(1, max(-1, $0)) }
        recent.append(contentsOf: bounded)
        if recent.count > window { recent.removeFirst(recent.count - window) }
        var sum: Float = 0
        for value in recent { sum += value * value }
        let level = (sum / Float(recent.count)).squareRoot()
        if !open {
            before.append(contentsOf: bounded)
            if before.count > lead * hop { before.removeFirst(before.count - lead * hop) }
            if level >= max(VoiceMeasure.least, 2.5 * floor) {
                onset += 1
            } else {
                onset = 0
                // Down at once, up slowly: a room that got louder is
                // learned in seconds, a syllable is not.
                floor = level < floor ? max(0.0002, 0.7 * floor + 0.3 * level) : min(0.05, floor * 1.003)
            }
            guard onset >= 2 else { return nil }
            open = true
            onset = 0
            quiet = 0
            body = before
            before.removeAll(keepingCapacity: true)
            opened = clock - body.count
            levels = [level]
            top = level
            return nil
        }
        body.append(contentsOf: bounded)
        levels.append(level)
        // The loud part of this utterance so far: its peak at first, its
        // 95th percentile once there is enough of it.
        if levels.count < 20 { top = max(top, level) } else if levels.count % 10 == 0 { top = VoiceMeasure.percentile(levels, 0.95) }
        let speaking = level >= max(VoiceMeasure.least, VoiceMeasure.share * top, 1.8 * floor)
        quiet = speaking ? 0 : quiet + 1
        // Two seconds in, and every second after: a level that hardly
        // moves is the room, not a person. It is let go at once, and the
        // noise estimate catches up, so the room does not hold the
        // segmenter until the cap.
        if levels.count >= 200, levels.count % 100 == 0,
           VoiceMeasure.percentile(levels, 0.95) < 2.5 * VoiceMeasure.percentile(levels, 0.1) {
            floor = min(0.05, max(floor, VoiceMeasure.percentile(levels, 0.5)))
            shut()
            return nil
        }
        guard quiet >= hang || body.count >= longest else { return nil }
        return close()
    }

    /// The stream ended, as a file does: whatever is open is closed as it
    /// stands. A microphone that is stopped does not call this; what it
    /// was collecting is dropped.
    mutating func flush() -> OwnerUtterance? {
        defer { reset() }
        return open ? close() : nil
    }

    private mutating func close() -> OwnerUtterance? {
        // Ended by a pause: most of the pause is dropped.
        let spare = (quiet - tail) * hop
        if spare > 0, body.count > spare { body.removeLast(spare) }
        let reading = VoiceMeasure.read(body)
        var sound: OwnerUtterance?
        if reading.flat {
            // No pause and no movement in it: the room, not a person. It
            // is not handed over, and the noise estimate catches up.
            floor = min(0.05, max(floor, reading.middle))
        } else if reading.voiced >= 0.3 {
            sound = OwnerUtterance(frames: VoiceFrames(rate: Self.rate, samples: body),
                                   start: Double(opened) / Double(Self.rate),
                                   end: Double(opened + body.count) / Double(Self.rate),
                                   voiced: reading.voiced)
        }
        shut()
        return sound
    }
}

/// The microphone as the filter needs it: whole utterances, a level for
/// the meter, and nothing else. No recogniser is attached to it.
@MainActor protocol OwnerEar: AnyObject {
    /// Whether the microphone may be used, asking the user if that was
    /// never decided. Only called after a deliberate click.
    func permitted() async -> Bool
    func start(longest: Double, onUtterance: @escaping (OwnerUtterance) -> Void,
               level: @escaping (Double) -> Void, onError: @escaping (String) -> Void) throws
    func stop()
}

/// The real one: an `AVAudioEngine` tap, converted to 16 kHz mono Float32
/// and cut by `VoiceSegmenter`. It does not run beside `VoiceMic`: a call
/// uses one or the other.
@MainActor final class OwnerMic: OwnerEar {
    private var engine: AVAudioEngine?
    private var generation = 0
    private var deviceChanged: NSObjectProtocol?

    func permitted() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    func stop() {
        generation += 1
        if let deviceChanged { NotificationCenter.default.removeObserver(deviceChanged) }
        deviceChanged = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    func start(longest: Double, onUtterance: @escaping (OwnerUtterance) -> Void,
               level: @escaping (Double) -> Void, onError: @escaping (String) -> Void) throws {
        stop()
        let epoch = generation
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw MindFailure.message("麦克风未接通。请在「隐私与安全性 → 麦克风」允许随声·对话。")
        }
        let audio = AVAudioEngine()
        let node = audio.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.channelCount > 0, source.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeakerRule.rate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target) else {
            throw MindFailure.message("当前麦克风输入不可用。")
        }
        let adapter = SampleAdapter(converter)
        let cutter = Cutter(longest)
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { [weak self] buffer, _ in
            let power = SampleAdapter.meter(buffer)
            var block: [Float]?
            if let ready = adapter.convert(buffer), let channel = ready.floatChannelData?.pointee {
                block = Array(UnsafeBufferPointer(start: channel, count: Int(ready.frameLength)))
            }
            let done = cutter.take(block)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == epoch else { return }
                guard let done else {
                    self.stop()
                    onError("输入中断，麦克风已关闭。")
                    return
                }
                level(power)
                done.forEach(onUtterance)
            }
        }
        engine = audio
        do {
            audio.prepare()
            try audio.start()
        } catch {
            stop()
            throw MindFailure.message("无法启动当前麦克风。")
        }
        deviceChanged = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == epoch else { return }
                self.stop()
                onError("音频设备已变更，麦克风已关闭。")
            }
        }
    }

    /// The segmenter behind a lock: the tap feeds it from the audio thread.
    private final class Cutter: @unchecked Sendable {
        private let lock = NSLock()
        private var segmenter: VoiceSegmenter
        private var misses = 0
        init(_ longest: Double) { segmenter = VoiceSegmenter(longest: longest) }
        /// A block that could not be converted is a gap: what was being
        /// collected is dropped. About a second of nothing but gaps is a
        /// broken input, reported as nil.
        func take(_ block: [Float]?) -> [OwnerUtterance]? {
            lock.withLock {
                guard let block else {
                    misses += 1
                    segmenter.reset()
                    return misses >= 20 ? nil : []
                }
                misses = 0
                return segmenter.feed(block)
            }
        }
    }
}

/// No microphone at all. The synthetic run gets this unless a test puts
/// its own ear in: nothing can be captured by accident.
@MainActor final class DeafEar: OwnerEar {
    func permitted() async -> Bool { false }
    func start(longest: Double, onUtterance: @escaping (OwnerUtterance) -> Void,
               level: @escaping (Double) -> Void, onError: @escaping (String) -> Void) throws {
        throw MindFailure.message("这次运行没有麦克风。")
    }
    func stop() {}
}
