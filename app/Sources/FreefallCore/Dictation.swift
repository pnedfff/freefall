import Foundation

/// Push to talk into an editable draft: the pure half. The app feeds it key,
/// permission, recogniser and timer events and performs the effects it returns
/// (FreefallApp/SpeechCapture.swift owns the microphone).
///
/// Rules it keeps:
/// - Only a press opens the microphone, and only with access already granted.
///   A permission answer never does, even if the key is still down: the user
///   presses again.
/// - Recording stops on release or after `maxSeconds`, whichever comes first.
/// - Every asynchronous callback carries the token of the press it belongs
///   to; one with an old token, or arriving after a cancel, changes nothing.
/// - Text only goes into the draft. Nothing here sends it.
public struct Dictation: Equatable, Sendable {
    public enum Auth: Equatable, Sendable { case granted, undetermined, denied, restricted }
    public enum Access: Equatable, Sendable { case granted, undetermined, blocked(Notice) }
    public enum Phase: Equatable, Sendable { case idle, authorizing, recording, finishing }

    /// One short line for the user; every one ends with a way forward.
    public enum Notice: Equatable, Sendable {
        case notDeclared, speechDenied, micDenied, restricted, unsupported, notAuthorized
        case pressAgain, micUnavailable, recognitionFailed, nothingHeard, timeLimit

        public var text: String {
            switch self {
            case .notDeclared: return "这个构建没有声明语音权限，暂时不能用语音，可直接打字。"
            case .speechDenied: return "语音识别未授权。可直接打字，或在 系统设置 > 隐私与安全性 > 语音识别 中允许 Freefall。"
            case .micDenied: return "麦克风未授权。可直接打字，或在 系统设置 > 隐私与安全性 > 麦克风 中允许 Freefall。"
            case .restricted: return "这台 Mac 限制了语音识别，可直接打字。"
            case .unsupported: return "这台 Mac 暂时不能在本机识别普通话（可在 系统设置 > 键盘 > 听写 中添加普通话后再试），可直接打字。"
            case .notAuthorized: return "还没有授权语音，可直接打字。"
            case .pressAgain: return "已授权。请再按住快捷键（或点麦克风）说话。"
            case .micUnavailable: return "麦克风打不开，可直接打字。"
            case .recognitionFailed: return "这次没有识别成功，可再说一次或直接打字。"
            case .nothingHeard: return "没有听清，可再说一次或直接打字。"
            case .timeLimit: return "已到 \(Int(Dictation.maxSeconds)) 秒上限，收音已停止。"
            }
        }
    }

    public enum Event: Equatable, Sendable {
        case press(Access)  // talk key down, or the microphone button
        case release
        case authorized(token: Int, Access)  // the permission prompts were answered
        case heard(token: Int, text: String, isFinal: Bool)
        case failed(token: Int, Notice)  // the microphone or the recogniser gave up
        case limit(token: Int)  // maxSeconds after startRecording
        case graceOver(token: Int)  // finishGrace after stopRecording
        case cancel
    }

    public enum Effect: Equatable, Sendable {
        case requestAccess(token: Int)  // answer with .authorized
        case startRecording(token: Int)  // open the microphone; schedule .limit
        case stopRecording(token: Int)  // close the microphone, let the recogniser finish; schedule .graceOver
        case abort  // close the microphone and drop the recogniser
        case draft(String)  // dictated text so far
        case notice(Notice)
        case present  // bring the draft where the user can see and edit it
    }

    public static let maxSeconds: Double = 20
    public static let finishGrace: Double = 2

    public private(set) var phase: Phase = .idle
    public private(set) var token = 0
    public private(set) var text = ""

    public init() {}

    /// What the two permissions add up to. On-device support is only asked
    /// about once both are granted.
    public static func access(speech: Auth, microphone: Auth, declared: Bool, onDevice: () -> Bool) -> Access {
        guard declared else { return .blocked(.notDeclared) }
        if speech == .restricted { return .blocked(.restricted) }
        if speech == .denied { return .blocked(.speechDenied) }
        if microphone == .denied || microphone == .restricted { return .blocked(.micDenied) }
        if speech == .undetermined || microphone == .undetermined { return .undetermined }
        return onDevice() ? .granted : .blocked(.unsupported)
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .press(let access):
            var out: [Effect] = []
            switch phase {
            case .authorizing, .recording: return []
            case .finishing:
                out.append(.abort)  // what was heard so far stays in the draft
                phase = .idle
            case .idle: break
            }
            token += 1
            text = ""
            switch access {
            case .blocked(let why):
                out += [.notice(why), .present]
            case .undetermined:
                phase = .authorizing
                out.append(.requestAccess(token: token))
            case .granted:
                phase = .recording
                out.append(.startRecording(token: token))
            }
            return out
        case .release:
            guard phase == .recording else { return [] }
            phase = .finishing
            return [.stopRecording(token: token), .present]
        case .authorized(let t, let access):
            guard t == token, phase == .authorizing else { return [] }
            phase = .idle
            switch access {
            case .granted: return [.notice(.pressAgain), .present]
            case .undetermined: return [.notice(.notAuthorized), .present]
            case .blocked(let why): return [.notice(why), .present]
            }
        case .heard(let t, let raw, let isFinal):
            guard t == token, phase == .recording || phase == .finishing else { return [] }
            text = Self.tidy(raw)
            guard isFinal else { return [.draft(text)] }
            var out: [Effect] = [.abort, text.isEmpty ? .notice(.nothingHeard) : .draft(text)]
            if phase == .recording { out.append(.present) }  // it ended by itself with the key still down
            phase = .idle
            return out
        case .failed(let t, let why):
            guard t == token, phase == .recording || phase == .finishing else { return [] }
            phase = .idle
            var out: [Effect] = [.abort]
            if text.isEmpty { out.append(.notice(why)) }
            out.append(.present)
            return out
        case .limit(let t):
            guard t == token, phase == .recording else { return [] }
            phase = .finishing
            return [.stopRecording(token: token), .notice(.timeLimit), .present]
        case .graceOver(let t):
            guard t == token, phase == .finishing else { return [] }
            phase = .idle
            var out: [Effect] = [.abort]
            if text.isEmpty { out.append(.notice(.nothingHeard)) }
            return out
        case .cancel:
            guard phase != .idle else { return [] }
            let open = phase != .authorizing
            phase = .idle
            token += 1
            return open ? [.abort] : []
        }
    }

    static let edge = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "。，、！？；：.,!?;:"))

    /// The recogniser may wrap a short phrase in spaces or end it with a full stop.
    public static func tidy(_ raw: String) -> String { raw.trimmingCharacters(in: edge) }
}

extension LocalVision {
    /// The recogniser writes Mandarin without spaces ("点击搜索") and the
    /// local commands are "verb target": put the space back after a leading
    /// verb. The user still sees and edits the draft before anything is sent.
    public static func spaced(_ dictated: String) -> String {
        let t = Dictation.tidy(dictated)
        for verb in ["查找", "点击", "输入"] where t.hasPrefix(verb) {
            let rest = Dictation.tidy(String(t.dropFirst(verb.count)))
            return rest.isEmpty ? verb : verb + " " + rest
        }
        return t
    }
}

/// The global talk key (Control+Option+Space) and what to say when it may not work.
public enum TalkKey {
    public static let label = "⌃⌥Space"
    public static let keyCode = 49  // kVK_Space
    public static let modifiers = 0x1000 | 0x0800  // Carbon controlKey | optionKey
    static let modifierMask = 0x0100 | 0x0200 | 0x0800 | 0x1000  // cmd, shift, option, control

    public struct Binding: Equatable, Sendable {
        public let label: String
        public let modifiers: Int
        public static let preferred = Binding(label: TalkKey.label, modifiers: TalkKey.modifiers)
        public static let alternate = Binding(label: "⌃⇧Space", modifiers: 0x1000 | 0x0200)
    }

    /// Skip enabled system shortcuts before trying Carbon. Other apps may
    /// still own one of the remaining keys, so registration must also succeed.
    public static func choose(system: [SystemShortcut], register: (Binding) -> Bool) -> Binding? {
        for option in [Binding.preferred, .alternate] {
            if system.contains(where: { $0.enabled && $0.keyCode == keyCode && $0.modifiers & modifierMask == option.modifiers }) {
                continue
            }
            if register(option) { return option }
        }
        return nil
    }

    /// One of the system's own shortcuts (Carbon CopySymbolicHotKeys).
    public struct SystemShortcut: Equatable, Sendable {
        public var keyCode: Int
        public var modifiers: Int
        public var enabled: Bool
        public init(keyCode: Int, modifiers: Int, enabled: Bool) {
            self.keyCode = keyCode
            self.modifiers = modifiers
            self.enabled = enabled
        }
    }

    /// nil when the key should work; otherwise what is in the way. The
    /// microphone button works either way.
    public static func conflict(registered: Bool, system: [SystemShortcut]) -> String? {
        guard registered else {
            return "快捷键 \(label) 没有注册成功，可能被其他程序占用。仍可点麦克风说话，或直接打字。"
        }
        let taken = system.contains { $0.enabled && $0.keyCode == keyCode && $0.modifiers & modifierMask == modifiers }
        guard taken else { return nil }
        return "\(label) 已由系统使用。请使用弹窗显示的备用快捷键，或点麦克风说话。"
    }
}
