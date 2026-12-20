import AppKit

/// The small symbols beside the rows of the status-bar menu. System symbols
/// only, drawn as templates so the menu tints them itself: light and dark,
/// highlighted and disabled. Every symbol sits on one canvas of the menu
/// font's size, so the titles stay in one column and the rows keep their
/// native height. A glyph says what a row is or does; it adds no ability.
/// Used from the main thread only, by the menu's owner.
enum MenuGlyph: CaseIterable {
    // What the call is doing, for the first row.
    case warming, connecting, connected, talking, muted, standby, restricted, waiting
    // What a row does when it is chosen.
    case connect, mute, unmute, rest, wake, lockWake, unlock, window
    case voice, voiceInUse, pauseReading, resumeReading, retryReading, hangUp, quit
    // "只听我说": not set up, on, paused, and on but unreadable.
    case ownerOff, ownerOn, ownerPaused, ownerBlocked
    /// The enrolment's microphone is open.
    case enrolling
    /// An empty canvas: a note, or a voice that is not the one in use.
    case blank

    /// The first name this system has is used. The names after it are
    /// older, plainer symbols of the same meaning, and none of them is the
    /// first choice of another row.
    var names: [String] {
        switch self {
        case .warming: return ["hourglass"]
        case .connecting: return ["dot.radiowaves.left.and.right", "antenna.radiowaves.left.and.right"]
        case .connected: return ["checkmark.circle"]
        case .talking: return ["waveform", "waveform.path"]
        case .muted: return ["mic.slash.circle", "speaker.slash.circle", "speaker.slash"]
        case .standby: return ["moon.zzz", "moon.circle"]
        case .restricted: return ["lock.shield", "lock.circle"]
        case .waiting: return ["phone.connection", "phone.circle"]
        case .connect: return ["phone", "phone.fill"]
        case .mute: return ["mic.slash", "mic.slash.fill"]
        case .unmute: return ["mic", "mic.fill"]
        case .rest: return ["moon", "moon.fill"]
        case .wake: return ["sun.max", "sunrise"]
        case .lockWake: return ["lock.display", "lock.rectangle", "lock"]
        case .unlock: return ["lock.open", "lock.open.fill"]
        case .window: return ["macwindow", "rectangle.on.rectangle"]
        case .voice: return ["person.wave.2", "waveform.circle"]
        case .ownerOff: return ["person.crop.circle", "person.circle"]
        case .ownerOn: return ["person.crop.circle.badge.checkmark", "checkmark.shield"]
        case .ownerPaused: return ["person.crop.circle.badge.minus", "pause.rectangle"]
        case .ownerBlocked: return ["person.crop.circle.badge.exclamationmark", "exclamationmark.shield"]
        case .enrolling: return ["mic.badge.plus", "mic.circle"]
        case .voiceInUse: return ["speaker.wave.2", "speaker.2"]
        case .pauseReading: return ["pause.circle", "pause"]
        case .resumeReading: return ["play.circle", "play"]
        case .retryReading: return ["arrow.clockwise", "arrow.triangle.2.circlepath"]
        case .hangUp: return ["phone.down", "phone.down.fill"]
        case .quit: return ["power", "xmark.circle"]
        case .blank: return []
        }
    }

    private static let point = NSFont.menuFont(ofSize: 0).pointSize
    /// One canvas for every row: a little wider than the menu font is tall.
    static let size = NSSize(width: ceil(point) + 5, height: ceil(point) + 3)
    private static var made = [MenuGlyph: NSImage]()

    /// The symbol name in use on this system, or nil when none exists.
    var symbolName: String? {
        names.first { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
    }

    /// One image per glyph, made once: rows can be compared by identity.
    var image: NSImage {
        if let ready = Self.made[self] { return ready }
        let plain = symbolName.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        let symbol = plain?.withSymbolConfiguration(.init(pointSize: Self.point, weight: .regular, scale: .medium)) ?? plain
        let canvas = NSImage(size: Self.size, flipped: false) { frame in
            guard let symbol, symbol.size.width > 0, symbol.size.height > 0 else { return true }
            // Centred, and never larger than it is: a wide symbol is fitted.
            let fit = min(1, frame.width / symbol.size.width, frame.height / symbol.size.height)
            let width = symbol.size.width * fit, height = symbol.size.height * fit
            symbol.draw(in: NSRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height))
            return true
        }
        canvas.isTemplate = true
        Self.made[self] = canvas
        return canvas
    }
}
