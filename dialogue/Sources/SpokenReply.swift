import Foundation
import Darwin

/// One speech engine and its weights. Only one family is ever loaded: the
/// worker gets this family's root as its first positional argument.
enum VoiceFamily: String, CaseIterable {
    case qwen, kokoro
    /// Relative to the public app’s data directory. `model.safetensors` must be inside.
    var folder: String {
        switch self {
        case .qwen: return "models/Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
        case .kokoro: return "models/Kokoro-82M-zh-MLX"
        }
    }
}

enum VoiceTone: String, CaseIterable, Identifiable {
    case aiden, dylan, uncle_fu, serena, vivian, zm_013, zm_029, zf_001, zf_003
    static let standard = VoiceTone.zf_001
    var id: String { rawValue }
    var family: VoiceFamily {
        switch self {
        case .aiden, .dylan, .uncle_fu, .serena, .vivian: return .qwen
        case .zm_013, .zm_029, .zf_001, .zf_003: return .kokoro
        }
    }
    /// How the voice sounds, in the words a user would ask for it.
    var words: String {
        switch self {
        case .aiden: return "清亮男声"
        case .dylan: return "京腔男声"
        case .uncle_fu: return "浑厚男声"
        case .serena: return "温柔女声"
        case .vivian: return "明亮女声"
        case .zm_013: return "利落男声"
        case .zm_029: return "沉稳男声"
        case .zf_001: return "清亮女声"
        case .zf_003: return "柔和女声"
        }
    }
    var male: Bool { words.hasSuffix("男声") }
    var trait: String { String(words.prefix(2)) }
    /// Names a user may say instead of the description, as `TurnText` keys.
    var cues: [String] {
        switch self {
        case .aiden: return ["aiden", "艾登"]
        case .dylan: return ["dylan", "迪伦"]
        case .uncle_fu: return ["unclefu", "福叔"]
        case .serena: return ["serena", "赛琳娜"]
        case .vivian: return ["vivian", "薇薇安"]
        default: return []
        }
    }
    private var name: String? {
        switch self {
        case .aiden: return "Aiden"
        case .dylan: return "Dylan"
        case .uncle_fu: return "Uncle Fu"
        case .serena: return "Serena"
        case .vivian: return "Vivian"
        default: return nil
        }
    }
    var title: String { (name ?? "Kokoro") + " · " + words }
    /// The short label beside the call state.
    var short: String { name ?? words }
    /// The way the voice is read out in a list.
    var spoken: String { name.map { $0 + "，" + words } ?? words }
}

/// A fixed local speech synthesizer, never a command runner. Keep the worker
/// warm, but make every playback interruptible and bind callbacks to its ticket.
@MainActor final class SpokenReply {
    struct Event: Decodable, Sendable {
        let id: Int
        let state: String
    }
    private var worker: Process?
    private var generation = 0
    private var sequence = 0
    private var writer: FileHandle?
    private var receiver: ((Event)->Void)?
    private(set) var ready = false
    private(set) var ticket = 0
    /// The engine that is loading or ready, and nil whenever there is none:
    /// after `close`, after a loss, and when a start failed before any
    /// worker existed. Which voice the user picked is the caller's to keep.
    private(set) var family: VoiceFamily?
    private var timer: Task<Void,Never>?
    private var launch: Task<Void,Never>?
    private var retiring = [Process]()

    /// Start the engine of one family. Whatever ran before is told to end
    /// and is gone before the new weights load: two engines never coexist,
    /// and a failure reports "offline" instead of falling back to the old one.
    func start(_ family:VoiceFamily, checkOnly:Bool = false, onEvent:@escaping (Event)->Void) {
        close()
        let revision = generation
        receiver = onEvent
        self.family = family
        launch = Task { [weak self] in
            await self?.retire()
            guard let self, revision == self.generation, !Task.isCancelled else {return}
            self.run(family,checkOnly:checkOnly,revision:revision)
        }
    }

    private func retire() async {
        for old in retiring {
            var waited = 0
            while old.isRunning && waited < 70 && !Task.isCancelled {
                if waited == 12 {old.terminate()}
                try? await Task.sleep(nanoseconds:50_000_000)
                waited += 1
            }
            if Task.isCancelled {return}
            if old.isRunning {kill(old.processIdentifier,SIGKILL)}
        }
        retiring.removeAll { !$0.isRunning }
    }

    private func run(_ family:VoiceFamily,checkOnly:Bool,revision:Int) {
        let fm = FileManager.default
        let user = DialoguePaths.base
        let runtime = user.appendingPathComponent("runtime")
        let home = runtime.appendingPathComponent("home")
        let binary = runtime.appendingPathComponent("mlx/bin/python")
        let folder = user.appendingPathComponent(family.folder)
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("VoiceRead.py"),
              fm.isExecutableFile(atPath:binary.path),fm.isReadableFile(atPath:script.path),
              fm.isReadableFile(atPath:folder.appendingPathComponent("model.safetensors").path) else {
            lost();return
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["-I","-u","-B",script.path,folder.path] + (checkOnly ? ["--check"] : [])
        process.environment = ["PATH":"/usr/bin:/bin","HOME":home.path,"TMPDIR":home.path,
                               "XDG_CACHE_HOME":home.path,"HF_HOME":home.path,"HF_HUB_OFFLINE":"1",
                               "TRANSFORMERS_OFFLINE":"1","LC_ALL":"en_US.UTF-8"]
        process.currentDirectoryURL = home
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try fm.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try process.run()
        } catch {lost();return}
        worker = process
        writer = input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        let reader = output.fileHandleForReading
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds:55_000_000_000)
            guard let self,!Task.isCancelled,revision == self.generation,!self.ready else {return}
            self.lost()
        }
        Task { [weak self] in
            do {
                for try await line in reader.bytes.lines {
                    guard let self, self.generation == revision else {return}
                    guard line.utf8.count <= 256,let event = try? JSONDecoder().decode(Event.self,from:Data(line.utf8)) else {
                        self.lost();return
                    }
                    if event.state == "ready" {
                        self.timer?.cancel()
                        self.ready = true
                    } else if event.id == 0 || event.id != self.ticket {continue}
                    if event.state == "played" || event.state == "failed" {self.ticket = 0}
                    self.receiver?(event)
                }
            } catch {}
            guard let self, self.generation == revision else {return}
            self.lost()
        }
    }

    @discardableResult private func send(_ packet:[String:Any]) -> Bool {
        guard let writer, worker?.isRunning == true else {return false}
        do {
            var frame = try JSONSerialization.data(withJSONObject:packet)
            guard frame.count < 4000 else {return false}
            frame.append(10)
            try writer.write(contentsOf:frame)
            return true
        } catch {return false}
    }
    /// A voice of another family is refused here: it is never read by the
    /// engine that happens to be loaded.
    @discardableResult func say(_ text:String,as tone:VoiceTone) -> Bool {
        guard ready, tone.family == family, (1...210).contains(text.count) else {return false}
        sequence += 1
        ticket = sequence
        if send(["op":"speak","id":ticket,"text":text,"voice":tone.rawValue]) {return true}
        lost()
        return false
    }
    func interrupt() {
        guard ticket != 0 else {return}
        ticket = 0
        if !send(["op":"stop"]) {lost()}
    }
    private func lost() {
        let old = receiver
        close()
        old?(Event(id:0,state:"offline"))
    }
    func close() {
        generation += 1
        timer?.cancel();timer = nil
        launch?.cancel();launch = nil
        ticket = 0;ready = false
        receiver = nil
        family = nil
        guard let process = worker else {return}
        send(["op":"end"])
        try? writer?.close()
        writer = nil
        worker = nil
        retiring.append(process)
        DispatchQueue.global().asyncAfter(deadline:.now()+2.5) {
            if process.isRunning {process.terminate()}
        }
    }
}
