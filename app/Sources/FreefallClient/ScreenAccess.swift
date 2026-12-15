import Combine
import CoreGraphics
import Foundation
import OSLog
import ScreenCaptureKit

/// Do not turn an empty display list or a system failure into a request for more access.
public enum ScreenIssue: Error, Equatable {
    case permission, noDisplay, practiceUnavailable, timeout, system(Int)

    init(_ error: Error) {
        if let issue = error as? ScreenIssue { self = issue; return }
        let e = error as NSError
        if e.domain == SCStreamError.errorDomain {
            switch SCStreamError.Code(rawValue: e.code) {
            case .userDeclined: self = .permission; return
            case .noDisplayList, .noCaptureSource: self = .noDisplay; return
            default: break
            }
        }
        self = e == ScreenCapturer.noDisplayError ? .noDisplay : .system(e.code)
    }

    public var message: String {
        switch self {
        case .permission:
            return "请在系统设置中允许 Freefall 录屏。开关已开？请退出再重新打开 Freefall。仍无效时，从录屏列表移除旧条目，再添加“应用程序”里的 Freefall。"
        case .noDisplay: return "没有可共享的屏幕。请确认显示器已连接、屏幕已解锁，再重新检测。"
        case .practiceUnavailable: return "请让练习窗口完整显示在一块屏幕上，再试一次。"
        case .timeout: return "检测超时。请先处理系统弹窗，再点“重新检测”。"
        case .system(let code): return "系统无法读取屏幕（错误 \(code)）。请重新检测；仍失败时请退出并重新打开 Freefall。"
        }
    }
}

/// Shared by setup and Privacy. Only explicit button presses can prompt.
/// All updates are on the main queue; a slow system dialog must not block it.
public final class ScreenAccess: ObservableObject {
    public enum Status: Equatable {
        case unknown, requesting, needsSettings, checking, allowed, verified, failed(ScreenIssue)
    }

    @Published public private(set) var status: Status = .unknown
    public var busy: Bool { status == .requesting || status == .checking }
    public var ready: Bool { status == .allowed || status == .verified }

    private let preflight: () -> Bool
    private let ask: () async -> Bool
    private let displaysAvailable: () async throws -> Bool
    private let timeout: TimeInterval
    private var lastPreflight: Bool?
    private var ticket = 0
    private let log = Logger(subsystem: "io.github.pnedfff.freefall", category: "ScreenAccess")

    public convenience init() {
        self.init(preflight: CGPreflightScreenCaptureAccess, ask: { CGRequestScreenCaptureAccess() }, displaysAvailable: {
            // Use the same API as ScreenCapturer.start(), but never start a stream or retain window metadata.
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            return !content.displays.isEmpty
        })
    }

    init(preflight: @escaping () -> Bool, ask: @escaping () async -> Bool,
         displaysAvailable: @escaping () async throws -> Bool, timeout: TimeInterval = 20) {
        self.preflight = preflight
        self.ask = ask
        self.displaysAvailable = displaysAvailable
        self.timeout = timeout
    }

    /// An unchanged, cached preflight must not undo a real ScreenCaptureKit result.
    public func refresh() {
        guard !busy else { return }
        let allowed = preflight()
        guard allowed != lastPreflight else { return }
        lastPreflight = allowed
        status = allowed ? .allowed : .unknown
        log.notice("Screen capture preflight: \(allowed, privacy: .public)")
    }

    public func request() {
        run(.requesting) { [ask] in await ask() ? .allowed : .needsSettings }
    }

    public func recheck() {
        run(.checking) { [displaysAvailable] in
            do { return try await displaysAvailable() ? .verified : .failed(.noDisplay) }
            catch { return .failed(ScreenIssue(error)) }
        }
    }

    public func report(_ issue: ScreenIssue) {
        finish(.failed(issue))
    }

    private func run(_ action: Status, work: @escaping () async -> Status) {
        guard !busy else { return }
        status = action
        ticket += 1
        let current = ticket
        Task { @MainActor [weak self] in
            let result = await work()
            guard let self, self.ticket == current else { return }
            self.finish(result)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.ticket == current else { return }
            self.finish(.failed(.timeout))
        }
    }

    private func finish(_ result: Status) {
        ticket += 1  // ignore late results, including those from a timed-out check
        let allowed = preflight()
        lastPreflight = allowed
        status = result == .needsSettings && allowed ? .allowed : result
        log.notice("Screen capture result: \(String(describing: self.status), privacy: .public)")
    }
}
