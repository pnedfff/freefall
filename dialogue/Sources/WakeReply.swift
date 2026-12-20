import AVFoundation
import Foundation

/// The optional “请讲” is synthesized on this Mac when Kokoro is installed.
/// A new installation has a short two-note cue, generated entirely in memory.
@MainActor final class WakeReply {
    private var player: AVAudioPlayer?
    private(set) var duration: TimeInterval = 0
    private(set) var spoken = false

    private static func chime() -> Data {
        let rate = 24000, length = 3840
        let size = length * 4
        var bytes = Data("RIFF".utf8)
        func number(_ value: Int, _ count: Int) {
            for i in 0..<count { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        number(36 + size, 4)
        bytes.append(Data("WAVEfmt ".utf8))
        number(16, 4); number(1, 2); number(1, 2)
        number(rate, 4); number(rate * 2, 4); number(2, 2); number(16, 2)
        bytes.append(Data("data".utf8))
        number(size, 4)
        for frequency in [660.0, 880.0] {
            for sample in 0..<length {
                let phase = Double.pi * Double(sample)
                let envelope = sin(phase / Double(length))
                number(Int(3400 * envelope * envelope * sin(2 * frequency * phase / Double(rate))), 2)
            }
        }
        return bytes
    }

    @discardableResult func prepare(silent: Bool = false) -> Bool {
        if player != nil { return true }
        let url = DialoguePaths.base.appendingPathComponent("runtime/PleaseSpeak.wav")
        var audio: AVAudioPlayer?
        if !silent, let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
           info.isRegularFile == true, let size = info.fileSize, (44...50000).contains(size),
           let bytes = try? Data(contentsOf: url), let voice = try? AVAudioPlayer(data: bytes),
           voice.duration > 0.2, voice.duration < 1.0 {
            audio = voice
            spoken = true
        }
        guard let source = audio ?? (try? AVAudioPlayer(data: Self.chime())) else { return false }
        duration = source.duration
        if silent { return true }
        guard source.prepareToPlay() else { return false }
        player = source
        return true
    }
    func play() -> Bool {
        guard let player else { return false }
        player.currentTime = 0
        return player.play()
    }
    var playing: Bool { player?.isPlaying ?? false }
    func stop() {
        if let player, player.isPlaying { player.pause(); player.currentTime = 0 }
    }
    func close() { player?.stop(); player = nil; spoken = false }
}
