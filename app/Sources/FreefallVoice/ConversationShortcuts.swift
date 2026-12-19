import Foundation
import FreefallCore

/// Exact control phrases can stop work without waiting for a model token.
/// Literal mode and message bodies are data. Ordinary requests, including
/// indirect ones the earlier command parser rejected, go to local inference.
@MainActor final class ConversationShortcuts: ShortTurns {
    private var dialog = DeskDialog()
    func reset() { dialog.reset() }

    func read(_ text: String, dictating: Bool, player: Bool, reviewing: Bool) -> ShortTurn? {
        let key = TogetherApps.key(text)
        let hadRecipient = dialog.pendingRecipient != nil
        if !dictating && !hadRecipient {
            let steps = TogetherParser.parse(text, voice: true).map(\.phrase)
            if steps.count == 2, case .step(.switchApp(let browser)) = steps[0],
               case .step(.browserTab(let title)) = steps[1] {
                return .action(VoiceStep(.tab, title, browser: browser))
            }
        }
        let intent = dialog.accept(text, context: DeskContext(dictating: dictating, player: player, taskActive: reviewing))
        switch intent {
        case .cancel, .end: return .action(.init(.cancel))
        case .confirm: return .hint("只会确认眼前这一步。发消息请到原应用中核对。")
        case .compose(let who): return .recipient(who)
        case .message(let who, let body): return .message(who, body)
        case .dictation(let on): return .listenForText(on)
        case .dictate(let data): return .literal(data)
        case .help: return .help
        case .reject(let hint):
            if hadRecipient { dialog.reset(); return .hint(hint) }
            if key.hasPrefix("确认") { return .hint("请单独确认这一步，或说「取消」。") }
        case .scroll(let up):
            if key.count <= 6 { return .action(.init(up ? .up : .down)) }
        case .media(let action):
            let op: VoiceStep.Op
            switch action {
            case .play: op = .play
            case .pause: op = .pause
            case .next: op = .next
            case .previous: op = .prev
            }
            if key.count <= 6 { return .action(.init(op)) }
        case .volume(let n):
            if key.count <= 15, (0...100).contains(n), !VoiceBoundary.malformedVolume(text) { return .action(.init(.vol,String(n))) }
        case .open(let app):
            if key.hasPrefix("打开") && VoiceDestination.bundles[TogetherApps.key(app)] != nil { return .action(.init(.open,app)) }
        case .together:
            if key == "暂停" || key == "等一等" { return .action(.init(.cancel)) }
            let clauses = TogetherParser.parse(text, voice: true)
            if clauses.count == 1, case .step(.browserTab(let title)) = clauses[0].phrase {
                return .action(VoiceStep(.tab, title))
            }
        default: break
        }
        return nil
    }
}
