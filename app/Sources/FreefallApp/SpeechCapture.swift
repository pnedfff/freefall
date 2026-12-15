import AVFoundation
import FreefallCore
import Speech

/// Mandarin push to talk, on this Mac only: AVAudioEngine feeds
/// SFSpeechRecognizer with on-device recognition required, so the audio never
/// leaves the machine. Nothing here prompts or opens the microphone by
/// itself; `Dictation` (FreefallCore) decides when.
final class SpeechCapture {
    enum Failure: Error { case unsupported, noInput }

    static let locale = Locale(identifier: "zh-CN")

    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var run = 0  // callbacks of an earlier recognition are dropped

    // MARK: - Access (none of these prompt)

    /// Asking without the usage strings in Info.plist ends the process, so an unbundled build never asks.
    static var declared: Bool {
        ["NSSpeechRecognitionUsageDescription", "NSMicrophoneUsageDescription"]
            .allSatisfy { Bundle.main.object(forInfoDictionaryKey: $0) != nil }
    }

    static var speechAuth: Dictation.Auth {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        case .restricted: return .restricted
        default: return .denied
        }
    }

    static var microphoneAuth: Dictation.Auth {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        case .restricted: return .restricted
        default: return .denied
        }
    }

    static var onDevice: Bool {
        guard let r = SFSpeechRecognizer(locale: locale) else { return false }
        return r.supportsOnDeviceRecognition && r.isAvailable
    }

    static func access() -> Dictation.Access {
        Dictation.access(speech: speechAuth, microphone: microphoneAuth, declared: declared, onDevice: { onDevice })
    }

    /// Show the system prompts that are still unanswered (speech first, then
    /// the microphone). Only ever called from a press, a click on the
    /// microphone, or the onboarding button. Answers on the main queue.
    static func requestAccess(done: @escaping (Dictation.Access) -> Void) {
        func finish() { DispatchQueue.main.async { done(access()) } }
        func askMicrophone() {
            guard microphoneAuth == .undetermined else { return finish() }
            AVCaptureDevice.requestAccess(for: .audio) { _ in finish() }
        }
        guard declared else { return finish() }
        guard speechAuth == .undetermined else { return speechAuth == .granted ? askMicrophone() : finish() }
        SFSpeechRecognizer.requestAuthorization { status in
            status == .authorized ? askMicrophone() : finish()
        }
    }

    // MARK: - One recognition

    var microphoneOpen: Bool { engine != nil }

    /// Open the microphone and recognise until `finish` or `abort`. The text
    /// and error callbacks arrive on the main queue; the level one does not.
    func start(onText: @escaping (String, Bool) -> Void, onError: @escaping () -> Void,
               onLevel: @escaping (Double) -> Void) throws {
        abort()
        guard let r = SFSpeechRecognizer(locale: Self.locale), r.supportsOnDeviceRecognition, r.isAvailable else {
            throw Failure.unsupported
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true  // strictly on this Mac; no server fallback
        req.shouldReportPartialResults = true
        req.addsPunctuation = false
        req.taskHint = .dictation
        let e = AVAudioEngine()
        let input = e.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
            onLevel(Self.level(buffer))
        }
        e.prepare()
        do { try e.start() } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        run += 1
        let mine = run
        engine = e
        recognizer = r
        request = req
        task = r.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            DispatchQueue.main.async {
                guard let self, self.run == mine else { return }
                if let text { onText(text, isFinal) } else if error != nil { onError() }
            }
        }
    }

    /// Key released: close the microphone and let the recogniser finish what it heard.
    func finish() {
        closeMicrophone()
        request?.endAudio()
    }

    /// Close the microphone and drop the recognition; its late callbacks are ignored.
    func abort() {
        run += 1
        closeMicrophone()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }

    private func closeMicrophone() {
        guard let e = engine else { return }
        e.inputNode.removeTap(onBus: 0)
        e.stop()
        engine = nil
    }

    /// 0...1 from dBFS -50...0, like `AudioLevel.level`, for the listening rings.
    static func level(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += channels[0][i] * channels[0][i] }
        let rms = (sum / Float(n)).squareRoot()
        guard rms > 0 else { return 0 }
        return Double(min(1, max(0, (20 * log10(rms) + 50) / 50)))
    }
}
