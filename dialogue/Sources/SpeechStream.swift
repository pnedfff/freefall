import Foundation
import AVFoundation
import Speech

struct SpokenSegment: Sendable {
    let text: String
    let start: Double
    let end: Double
    let final: Bool
    var clip: VoiceClip?
}

@available(macOS 26.0, *)
enum Mandarin {
    static func recognizer() async throws -> DictationTranscriber {
        let locales = await DictationTranscriber.installedLocales
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")),
              locales.contains(where: { $0.identifier == locale.identifier }) else {
            throw MindFailure.message("找不到本机普通话听写资源。可在系统设置中添加普通话听写，或先打字。")
        }
        return DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
    }

    /// Domain terms improve homophones (for example page vs. night) without
    /// teaching the language model a list of utterances. Never use contacts,
    /// document titles, clipboard or text from a user's screen as vocabulary.
    static func configure(_ analyzer: SpeechAnalyzer, vocabulary: [String] = []) async throws {
        let terms = ["这页","网页","当前页面","这篇","上一页","下一页","选区","备忘录","窗口","通知",
                     "上一首","下一首","小一点","改一下","翻译","音量","选中","暂停","继续","浏览器",
                     "提醒事项","再来","总结","标签页","上一版"]
        let context = AnalysisContext()
        context.contextualStrings = [.general: terms + vocabulary.filter { !terms.contains($0) }]
        try await analyzer.setContext(context)
    }

    static func listen(_ recognizer: DictationTranscriber, onSegment: @escaping @Sendable (SpokenSegment) async -> Void) async throws {
        for try await event in recognizer.results {
            try Task.checkCancellation()
            await onSegment(SpokenSegment(text: String(event.text.characters),
                                          start: event.range.start.seconds, end: event.range.end.seconds, final: event.isFinal))
        }
    }
}

/// A recognizer can otherwise coalesce several spoken requests into a
/// single final result. Ask it to seal just the audio already received at a
/// quiet boundary. Never promote provisional words to executable text.
enum SpeechPacing {
    static func filler(_ text: String) -> Bool {
        let key = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return !key.isEmpty && key.count <= 5 && key.allSatisfy { "嗯呃唔额啊噢哦诶".contains($0) }
    }

    static func quietInterval(after text: String) -> Double {
        let key = text.filter { $0.isLetter || $0.isNumber }
        if filler(key) { return 1.05 }
        if ["我想","我要","我想让你","帮我把","等我说完","还有就是","请打开我的","我刚才说的",
            "我说的是","然后","那个","我先","接下来","先看一下这个"].contains(where: key.hasSuffix) {
            return 0.9
        }
        return 0.46
    }
}

struct SpeechBreak {
    private var pause = 0.46
    private var floor = 0.006
    private var voiced = 0.0
    private var quiet = 0.0

    mutating func hypothesis(_ event: SpokenSegment) {
        pause = event.final ? 0.46 : SpeechPacing.quietInterval(after: event.text)
    }

    mutating func update(power: Double, seconds: Double) -> Bool {
        guard seconds.isFinite, seconds > 0, seconds < 1, power.isFinite else { return false }
        let level = min(1, max(0, power))
        let speech = level > max(0.026, min(0.18, 3.25 * floor))
        if speech {
            voiced += seconds
            quiet = 0
            return false
        }
        floor = max(0.001, floor * 0.94 + 0.06 * level)
        quiet += seconds
        guard quiet >= pause else { return false }
        let shouldSeal = voiced >= 0.07
        voiced = 0
        quiet = 0
        return shouldSeal
    }
}

/// Microphone input and the file test use the same offline transcriber. There
/// is no speech service, server fallback or automatic language-pack download.
@available(macOS 26.0, *)
@MainActor
final class VoiceMic {
    private var engine: AVAudioEngine?
    private var analysis: SpeechAnalyzer?
    private var events: Task<Void, Never>?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var generation = 0
    private var boundary = SpeechBreak()
    private var seal: Task<Void, Never>?
    private var deviceChanged: NSObjectProtocol?

    func stop() {
        generation += 1
        seal?.cancel()
        seal = nil
        boundary = SpeechBreak()
        if let deviceChanged { NotificationCenter.default.removeObserver(deviceChanged) }
        deviceChanged = nil
        events?.cancel()
        events = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        input?.finish()
        input = nil
        if let analysis { Task { await analysis.cancelAndFinishNow() } }
        analysis = nil
    }

    func start(vocabulary: [String], refine: Bool = false, onSegment: @escaping (SpokenSegment) -> Void, level: @escaping (Double) -> Void,
               onError: @escaping (String) -> Void) async throws {
        stop()
        let epoch = generation
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard epoch == generation else { throw CancellationError() }
            throw MindFailure.message(granted ? "麦克风已允许。再点一下开始说话。" : "未允许麦克风，可以直接打字。")
        }
        guard mic == .authorized else { throw MindFailure.message("请在隐私与安全性里允许随声使用麦克风，或直接打字。") }
        let rec = try await Mandarin.recognizer()
        guard epoch == generation else { throw CancellationError() }
        let audio = AVAudioEngine()
        let node = audio.inputNode
        let source = node.outputFormat(forBus: 0)
        guard source.channelCount > 0, source.sampleRate > 0,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [rec], considering: source),
              let converter = AVAudioConverter(from: source, to: format) else {
            throw MindFailure.message("当前麦克风输入不可用。")
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [rec])
        try await Mandarin.configure(analyzer, vocabulary: vocabulary)
        try await analyzer.prepareToAnalyze(in: format)
        guard epoch == generation else { throw CancellationError() }
        let (sequence, sink) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(48))
        try await analyzer.start(inputSequence: sequence)
        guard epoch == generation else {
            sink.finish()
            await analyzer.cancelAndFinishNow()
            throw CancellationError()
        }
        let audioWindow = refine ? UtteranceBuffer() : nil
        analysis = analyzer
        input = sink
        events = Task { [weak self] in
            do {
                try await Mandarin.listen(rec) { [weak self] segment in
                    let audio = segment.final ? audioWindow?.take(from: segment.start, to: segment.end) : nil
                    await MainActor.run { [weak self] in
                        guard self?.generation == epoch else { return }
                        self?.boundary.hypothesis(segment)
                        var value = segment
                        value.clip = audio
                        onSegment(value)
                    }
                }
            } catch is CancellationError { return }
            catch { }
            guard let self, self.generation == epoch else { return }
            self.stop()
            onError("听写已停止。请再点麦克风，刚才未完成的指令已取消。")
        }
        // The tap owns this converter. It yields a fresh buffer; the engine
        // may immediately reuse its input after this callback returns.
        let adapter = SampleAdapter(converter)
        node.installTap(onBus: 0, bufferSize: 2048, format: source) { [weak self] buffer, _ in
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            let power = SampleAdapter.meter(buffer)
            let result = adapter.convert(buffer).map { ready in
                audioWindow?.append(ready)
                return sink.yield(AnalyzerInput(buffer: ready))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == epoch else { return }
                guard case .enqueued? = result else {
                    self.stop()
                    onError("输入中断，请再说一次。")
                    return
                }
                level(power)
                guard self.boundary.update(power: power, seconds: seconds), self.seal == nil else { return }
                self.seal = Task { [weak self] in
                    do { try await analyzer.finalize(through: nil) }
                    catch {
                        guard let self, self.generation == epoch else { return }
                        self.stop()
                        onError("没能分清刚才那句话，请重新开启麦克风。")
                    }
                    if self?.generation == epoch { self?.seal = nil }
                }
            }
        }
        engine = audio
        do {
            audio.prepare()
            try audio.start()
            deviceChanged = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                                   object: audio, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == epoch else { return }
                    self.stop()
                    onError("音频设备已变更。再点一下麦克风继续。")
                }
            }
        }
        catch {
            stop()
            throw MindFailure.message("无法启动当前麦克风。")
        }
    }
}

final class SampleAdapter: @unchecked Sendable {
    private let converter: AVAudioConverter
    init(_ converter: AVAudioConverter) { self.converter = converter; converter.primeMethod = .none }
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = converter.outputFormat
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate)) + 16
        guard let dest = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var failure: NSError?
        let state = converter.convert(to: dest, error: &failure) { _, status in
            guard !supplied else { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        return state != .error && dest.frameLength > 0 ? dest : nil
    }
    static func meter(_ input: AVAudioPCMBuffer) -> Double {
        guard let channel = input.floatChannelData?.pointee, input.frameLength > 0 else { return 0 }
        var squares: Float = 0
        for i in stride(from: 0, to: Int(input.frameLength), by: 4) { squares += channel[i] * channel[i] }
        return min(1, Double(sqrt(squares * 4 / Float(input.frameLength))) * 9)
    }
}
