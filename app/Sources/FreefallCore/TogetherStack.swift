import Foundation

extension TogetherSession {
    /// The views distinguish an actual return from an unrelated new lookup.
    package var returningJob: TogetherJob? {
        guard let flight, flight.resumeID != nil else { return nil }
        return flight
    }

    /// How many tasks may wait under the one in hand. One more is refused; none is pushed out.
    public static let maxSuspended = 5

    /// A task that was set aside for one that goes first ("先做这一件").
    ///
    /// It keeps what the task still has to do and what its words meant, apart from the list
    /// the user sees: trimming that list, or anything said for another task, cannot change it.
    /// It keeps no position on the screen, no approval and no job. When it comes back its
    /// steps look again, and a click or text is asked about again.
    public struct SuspendedTask: Equatable, Identifiable, Sendable {
        /// The same for as long as the task waits, and never used twice in a session.
        public let id: Int
        /// The step it stopped at, short and safe to show. Never what was typed or selected.
        public let label: String
        /// The app it was working in when it was set aside, not the one that came after.
        public let app: TogetherApp?

        /// Its unfinished steps, in order, all paused. One turns to done when a job that was
        /// cut off reports that it had already happened.
        var items: [Item]
        var lane: Int
        var goal: String
        var context: TogetherApp?
        var found: Found?
        var carried: String?
        var horizon: Int
        var awaitingCorrection: Bool
        var disputed: String?
        /// What went first stopped short: it failed, was declined, was not answered or was
        /// given up. From then on this task comes back only when asked ("继续"), whatever
        /// else is asked for and done in between.
        package internal(set) var manual = false

        /// A step that changes something was cut off and has not said whether it happened.
        /// Going to an app again is harmless; anything else waits for the user to check.
        var unsure: Bool {
            items.contains { $0.state == .held && $0.commitGeneration != nil && !$0.step.isSwitch }
        }

        static func label(_ step: TogetherStep) -> String {
            switch step {
            case .type: return "输入文字"
            case .grab, .typeCarried: return "摘录文字"
            default: return step.words
            }
        }
    }
}
