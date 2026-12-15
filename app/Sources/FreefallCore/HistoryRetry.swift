import Foundation

/// A retry carries the original words, never the old mode, coordinates or approvals.
public struct HistoryRetry: Equatable, Identifiable {
    public enum Action { case preview, edit, review }
    public let id: String
    public let title: String
    public let provider: String
    public let action: Action

    public init?(id: String, title: String, state: String, provider: String) {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state == "stopped" || state == "done", !text.isEmpty else { return nil }
        self.id = id
        self.title = text
        self.provider = provider
        if !LocalVision.isLocal(provider) {
            // Old records do not say which provider saw this text. Review before sharing it.
            action = .review
        } else {
            action = LocalVision.draftIssue(text, provider: provider) == nil ? .preview : .edit
        }
    }

    public func previewText(edited: String? = nil, currentProvider: String) -> String? {
        guard provider == currentProvider, action == .preview || edited != nil else { return nil }
        let text = (edited ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, LocalVision.draftIssue(text, provider: provider) == nil else { return nil }
        return text
    }
}
