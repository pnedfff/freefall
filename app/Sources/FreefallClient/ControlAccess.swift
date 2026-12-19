import CoreGraphics
import OSLog

/// Only this application's trust counts. A check in the launcher or a
/// previous build does not establish that the current process can act.
public struct ControlAccess {
    public enum Missing: Equatable {
        case accessibility, inputMonitoring
        public var pane: String {
            self == .accessibility ? "Privacy_Accessibility" : "Privacy_ListenEvent"
        }
        public var message: String {
            switch self {
            case .accessibility:
                return "需要辅助功能权限才能操作其他应用。授权后会自动检测，不会自动执行。"
            case .inputMonitoring:
                return "辅助功能已生效，但还不能监听两次 Esc。请在“输入监控”里允许 Freefall。"
            }
        }
    }

    private let trusted: () -> Bool
    private let canListen: () -> Bool
    private let prompt: () -> Void

    public init() {
        self.init(trusted: { AXPermission.trusted }, canListen: CGPreflightListenEventAccess,
                  prompt: { _ = AXPermission.check(prompt: true) })
    }

    init(trusted: @escaping () -> Bool, canListen: @escaping () -> Bool, prompt: @escaping () -> Void) {
        self.trusted = trusted
        self.canListen = canListen
        self.prompt = prompt
    }

    /// Real use is gated by installing the stop tap, not just a preflight.
    public func missingForStart(installTap: () -> Bool) -> Missing? {
        guard trusted() else { return .accessibility }
        return installTap() ? nil : .inputMonitoring
    }

    /// Rechecking must never start a tap or replay the previous request.
    public func recheck(_ issue: Missing) -> Missing? {
        guard trusted() else { return .accessibility }
        if issue == .inputMonitoring && !canListen() { return .inputMonitoring }
        return nil
    }

    /// The native prompt is asynchronous. Its return is not the user's answer.
    public func requestAccessibility() {
        if !trusted() { prompt() }
    }

    public func reportTrust() {
        let allowed = trusted()
        Logger(subsystem: "io.github.pnedfff.freefall", category: "ControlAccess")
            .notice("Accessibility (this build): \(allowed, privacy: .public)")
    }
}
