import AppKit
import FreefallCore

/// Only fixed, local lesson audio can be played. There is intentionally no
/// API accepting user text, recording sound or invoking a voice service.
protocol PracticeVoice: AnyObject {
    func play(_ lesson: TogetherGuide, line: Int) -> Bool
    func stop()
}

final class LocalPracticeVoice: PracticeVoice {
    private let directory: URL
    private var sound: NSSound?

    init?(bundle: Bundle = .main) {
        guard let folder = bundle.resourceURL?.appendingPathComponent("PracticeAudio", isDirectory: true),
              TogetherGuide.sequence.allSatisfy({ lesson in
                  lesson.script.indices.allSatisfy { index in
                      FileManager.default.isReadableFile(atPath: folder.appendingPathComponent(lesson.clip(index)).path)
                  }
              }) else { return nil }
        directory = folder
    }

    func play(_ lesson: TogetherGuide, line: Int) -> Bool {
        stop()
        let file = directory.appendingPathComponent(lesson.clip(line))
        sound = NSSound(contentsOf: file, byReference: false)
        return sound?.play() == true
    }

    func stop() {
        sound?.stop()
        sound = nil
    }
}
