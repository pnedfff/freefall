import FreefallCore

/// In-memory, equality-only evidence. This never reaches the recognizer,
/// the task labels or storage. A window number alone cannot tell tabs apart.
public struct TogetherLocation: Equatable, Sendable {
    private let window: UInt32
    private let document: String?
    private let title: String

    package func identifies(window number: UInt32) -> Bool { window == number }

    public init?(window: UInt32, document: String? = nil, title: String) {
        guard window != 0, !title.isEmpty || document?.isEmpty == false else { return nil }
        self.window = window
        self.document = document
        self.title = title
    }
}

struct ReturnAddress {
    let app: TogetherApp?
    let location: TogetherLocation?

    func matches(_ target: TogetherApp, in world: TogetherWorld) -> Bool {
        guard target == app, let location else { return false }
        return world.taskLocation(in: target) == location
    }
}
