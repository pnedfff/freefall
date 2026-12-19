import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore

extension MacWorkspace {
    /// Only these static Apple events can be sent. No model text, application
    /// name, selection or message is evaluated as a script.
    private func apple(_ source: String) throws -> NSAppleEventDescriptor {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { throw MindFailure.badReply }
        let output = script.executeAndReturnError(&error)
        guard error == nil else {
            throw MindFailure.message("系统没有执行这一步。请核对「隐私与安全性 → 自动化」权限。")
        }
        return output
    }

    func setting(_ step: VoiceStep, ticket: TurnPermit) async throws -> String {
        try ticket.check()
        switch step.op {
        case .vol, .by:
            guard let amount = Int(step.arg) else { throw MindFailure.badReply }
            let actual = Int(try apple("output volume of (get volume settings)").int32Value)
            let desired = step.op == .vol ? amount : min(100, max(0, actual + amount))
            guard (0...100).contains(desired), step.op != .by || (-30...30).contains(amount) else { throw MindFailure.badReply }
            try ticket.check()
            let readback = try apple("set volume output volume \(desired)\nreturn output volume of (get volume settings)").int32Value
            guard abs(Int(readback) - desired) <= 2 else { throw MindFailure.message("这个音频设备不支持调节系统音量。") }
            return "系统音量 \(readback)%"
        case .dark, .light, .theme:
            let old = try apple("tell application \"System Events\" to tell appearance preferences to return dark mode").booleanValue
            let value = step.op == .dark || (step.op == .theme && !old)
            if old != value {
                try ticket.check()
                let change = value ? "set dark mode to true" : "set dark mode to false"
                let now = try apple("tell application \"System Events\" to tell appearance preferences\n\(change)\nreturn dark mode\nend tell").booleanValue
                guard now == value else { throw MindFailure.message("外观没有改变。") }
            }
            return value ? "已使用深色外观" : "已使用浅色外观"
        case .next, .prev, .play, .pause:
            let players = NSWorkspace.shared.runningApplications.filter {
                VoiceDestination.players.contains(($0.bundleIdentifier ?? "").lowercased()) && !$0.isTerminated
            }
            guard let app = players.first(where: { $0.isActive }) ?? (players.count == 1 ? players.first : nil) else {
                throw MindFailure.message(players.isEmpty ? "请先打开音乐 App。" : "有多个播放器，请先切到想控制的那个。")
            }
            let command: String
            switch step.op {
            case .next: command = "next track"
            case .prev: command = "previous track"
            case .play: command = "play"
            default: command = "pause"
            }
            try ticket.check()
            switch app.bundleIdentifier?.lowercased() {
            case "com.apple.music":
                _ = try apple("tell application id \"com.apple.Music\" to \(command)")
            case "com.spotify.client":
                _ = try apple("tell application id \"com.spotify.client\" to \(command)")
            default:
                guard let target = current, target.pid == app.processIdentifier else {
                    throw MindFailure.message("请先切到网易云音乐。")
                }
                let verb: String
                switch step.op {
                case .next: verb = "下一首"
                case .prev: verb = "上一首"
                case .play: verb = "播放"
                default: verb = "暂停"
                }
                let music = TogetherMac()
                let outcome = await Task.detached {
                    guard ticket.current, let here = music.taskLocation(in: target),
                          case .found(let button) = music.locate(verb, in: target), button.handle != 0,
                          !button.secure, button.label == verb, ticket.current else {
                        return TogetherAct(ok: false, note: "没有找到唯一的「\(verb)」控件。")
                    }
                    return music.press(button, in: target) { ticket.current && music.taskLocation(in: target) == here }
                }.value
                guard outcome.ok else { throw MindFailure.message(outcome.note) }
            }
            return "\(app.localizedName ?? "音乐") · \(step.title)"
        default: throw MindFailure.badReply
        }
    }
}
