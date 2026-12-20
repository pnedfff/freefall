import Foundation

/// Why the desk was left. `screenLocked` stands for the two signals an app
/// is given around a lock: the display going to sleep, and "protected data
/// will become unavailable". Neither proves that the screen is locked, and
/// a lock that sends neither is never seen here. The whole machine going to
/// sleep, or another user's session coming forward, are different: nobody
/// is expected to be talking to this call, so the microphone always closes.
enum Away {
    case screenLocked, systemSleep, sessionSwitched
}

/// What leaving does to an open call. These are decisions about our own
/// microphone only. Nothing here locks, unlocks or keeps the system awake,
/// and a system notification is a hint, never proof of who is at the desk.
enum LockPolicy {
    enum Action: Equatable {
        case ignore
        /// Close the microphone. Only the user's own click reopens it.
        case mute
        /// Keep the already open microphone for the wake word alone, with
        /// every draft, reply and sound from before the signal thrown away.
        /// A call that is choosing or previewing a session does not get
        /// this: the caller closes its microphone instead.
        case guardedStandby
    }

    static func action(for away: Away, connected: Bool, opening: Bool, allowed: Bool) -> Action {
        switch away {
        case .systemSleep, .sessionSwitched:
            return connected || opening ? .mute : .ignore
        case .screenLocked:
            if connected && allowed { return .guardedStandby }
            return connected || opening ? .mute : .ignore
        }
    }

    /// Titles, history and settings come back only when the system reports
    /// the desk open again, and the user then confirms by hand.
    static func mayRestore(protectedDataAvailable: Bool, displayAwake: Bool) -> Bool {
        protectedDataAvailable && displayAwake
    }
}
