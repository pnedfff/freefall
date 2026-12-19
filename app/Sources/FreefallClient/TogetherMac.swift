import AppKit
import ApplicationServices
import FreefallCore
import ScreenCaptureKit
import SwiftUI

/// 「一起做」 on a real Mac. Looking uses the Accessibility tree of the one
/// app asked about and, when that has no answer and screen recording is
/// already allowed, on-device text recognition of that app's front window.
/// Acting goes through `Executor` in background mode (Accessibility first,
/// else events addressed to that process), so the real pointer and keyboard
/// stay with the user. Nothing here prompts for a permission, launches an
/// app, reads the clipboard, or sends anything off this Mac.
public final class TogetherMac: TogetherWorld {
    let overlay: OverlayController?
    let own = ProcessInfo.processInfo.processIdentifier
    let executor = Executor(mode: .background)
    private let lock = NSLock()
    private var elements: [Int: AXNode] = [:]
    private var nextHandle = 1

    public init(overlay: OverlayController? = nil) { self.overlay = overlay }

    // MARK: - Apps

    public func runningApps() -> [TogetherApp] {
        NSWorkspace.shared.runningApplications.compactMap { app -> TogetherApp? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != own,
                  let name = app.localizedName, !name.isEmpty else { return nil }
            return TogetherApp(pid: app.processIdentifier, name: name, bundleID: app.bundleIdentifier)
        }
    }

    public func frontApp() -> TogetherApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != own, !app.isTerminated else { return nil }
        return TogetherApp(pid: app.processIdentifier, name: app.localizedName ?? "", bundleID: app.bundleIdentifier)
    }

    public func activate(_ app: TogetherApp) {
        guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { return }
        if running.isHidden { _ = running.unhide() }
        NSApp.yieldActivation(to: running)
        _ = running.activate(options: [.activateAllWindows])
        // A background app's request can be declined; the Accessibility attribute is the documented second way.
        if AXPermission.trusted { AXNode.application(pid: app.pid).set(kAXFrontmostAttribute, kCFBooleanTrue) }
    }

    // MARK: - Looking

    static let noAccess = "在其他应用里查找，需要「辅助功能」或「录屏」权限。请在 系统设置 > 隐私与安全性 中允许 Freefall，一起做不会自动申请。"

    /// App activation can precede the real window. During the transition the
    /// window list may show nothing or just the small Stage Manager thumbnail.
    /// Match the app's focused window before reading or marking its contents.
    static func displayed(_ windows: [ChatWindow], focused: CGRect?) -> ChatWindow? {
        let main = windows.filter { $0.layer == 0 }
        guard let first = main.first else { return nil }
        if first.protected || focused == nil { return first }
        let matches = main.filter { Self.matches(focused, $0) }
        return matches.count == 1 ? matches[0] : nil
    }

    func frontWindow(_ app: TogetherApp, wait: Bool = false) -> ChatWindow? {
        guard let running = NSRunningApplication(processIdentifier: app.pid),
              running.bundleIdentifier == app.bundleID else { return nil }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.25)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        repeat {
            let windows = ChatWindow.visible(app.pid)
            let focused = AXPermission.trusted
                ? (root.node(kAXFocusedWindowAttribute) ?? root.node(kAXMainWindowAttribute))?.frame : nil
            if let window = Self.displayed(windows, focused: focused) { return window }
            guard wait, running.isActive, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            // The runner's worker queue, never the UI or speech callbacks.
            Thread.sleep(forTimeInterval: 0.04)
        } while !running.isTerminated
        return nil
    }

    /// WindowServer can redact sharing metadata if this build is missing
    /// Screen Recording access. Neither case permits a read or an action.
    static func protected(_ app: TogetherApp, screenAllowed: Bool = CGPreflightScreenCaptureAccess()) -> String {
        guard screenAllowed else {
            return "无法核实窗口共享状态。在 Freefall 设置 → 隐私 → 屏幕录制中点「重新检测」。"
        }
        return "「\(app.name)」的窗口未共享。请手动切到目标，或换一个允许共享的窗口。"
    }

    /// Read only the identity of the requested app's window. Never use an
    /// image, page contents or a cached rectangle to infer a return address.
    public func taskLocation(in app: TogetherApp) -> TogetherLocation? {
        // An app can already be active while Stage Manager is still expanding it.
        guard AXPermission.trusted, let window = frontWindow(app, wait: true),
              window.sharingReported, !window.protected else { return nil }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.25)
        guard let node = root.node(kAXFocusedWindowAttribute) ?? root.node(kAXMainWindowAttribute),
              node.pid == app.pid, Self.matches(node.frame, window) else { return nil }
        let location = TogetherLocation(window: window.id, document: node.string(kAXDocumentAttribute), title: node.title)
        return frontWindow(app) == window ? location : nil
    }

    /// In the Stage Manager strip, WindowServer reports the same window
    /// number with thumbnail bounds. AX keeps the original, full-size frame.
    /// Accept that discrepancy only for reactivation of a single verified
    /// window. The runner still requires taskLocation on the full-size window.
    public func canReactivate(_ app: TogetherApp, at saved: TogetherLocation) -> Bool {
        guard AXPermission.trusted, let running = NSRunningApplication(processIdentifier: app.pid),
              running.bundleIdentifier == app.bundleID, !running.isTerminated, !running.isHidden else { return false }
        if let full = taskLocation(in: app) { return full == saved }
        guard !running.isActive else { return false }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.25)
        guard let node = root.node(kAXFocusedWindowAttribute) ?? root.node(kAXMainWindowAttribute),
              node.pid == app.pid, let frame = node.frame,
              let window = Self.returnThumbnail(ChatWindow.visible(app.pid), pid: app.pid, saved: saved, focused: frame)
        else { return false }
        let windows = root.windows
        guard windows.count == 1, CFEqual(windows[0].element, node.element),
              node.attr(kAXMinimizedAttribute) as? Bool == false,
              TogetherLocation(window: window.id, document: node.string(kAXDocumentAttribute), title: node.title) == saved
        else { return false }
        return !running.isHidden && !running.isTerminated &&
            Self.returnThumbnail(ChatWindow.visible(app.pid), pid: app.pid, saved: saved, focused: frame) == window
    }

    static func returnThumbnail(_ windows: [ChatWindow], pid: pid_t, saved: TogetherLocation, focused: CGRect) -> ChatWindow? {
        let normal = windows.filter { $0.layer == 0 }
        guard normal.count == 1, let window = normal.first, window.pid == pid,
              window.sharingReported, !window.protected, saved.identifies(window: window.id),
              window.frame.width + 4 < focused.width, window.frame.height + 4 < focused.height else { return nil }
        return window
    }

    public func locate(_ text: String, in app: TogetherApp) -> TogetherSight {
        let key = TogetherApps.key(text)
        guard !key.isEmpty else { return .none }
        guard let window = frontWindow(app, wait: true) else { return .none }
        if window.protected { return .blocked(Self.protected(app)) }
        let trusted = AXPermission.trusted
        if trusted {
            let hits = axHits(key, window: window)
            let picked = Self.pick(hits.map { $0.candidate })
            if let i = picked.index {
                let hit = hits[i]
                return .found(TogetherTarget(label: hit.candidate.label, kind: Self.kind(hit.role), frame: hit.candidate.frame,
                                             pid: app.pid, secure: false, handle: remember(hit.node)))
            }
            if picked.count > 1 { return .many(picked.count) }
        }
        // No answer from the app itself: read the picture of its front window, if that is already allowed.
        guard CGPreflightScreenCaptureAccess() else { return trusted ? .none : .blocked(Self.noAccess) }
        guard frontWindow(app) == window, let words = Self.read(window), frontWindow(app) == window else { return .none }
        var candidates: [Candidate] = []
        for word in words {
            let name = TogetherApps.key(word.text)
            guard !name.isEmpty else { continue }
            if name == key {
                candidates.append(Candidate(label: word.text, frame: word.box.offsetBy(dx: window.frame.minX, dy: window.frame.minY),
                                            exact: true, pressable: false))
            } else if let range = name.range(of: key) {
                // Part of a line: the share of its width the words take.
                let from = CGFloat(name.distance(from: name.startIndex, to: range.lowerBound)) / CGFloat(name.count)
                let width = CGFloat(key.count) / CGFloat(name.count)
                let box = CGRect(x: word.box.minX + word.box.width * from, y: word.box.minY, width: word.box.width * width, height: word.box.height)
                candidates.append(Candidate(label: word.text, frame: box.offsetBy(dx: window.frame.minX, dy: window.frame.minY),
                                            exact: false, pressable: false))
            }
        }
        let picked = Self.pick(candidates)
        if let i = picked.index {
            return .found(TogetherTarget(label: candidates[i].label, kind: "文字", frame: candidates[i].frame, pid: app.pid))
        }
        return picked.count > 1 ? .many(picked.count) : .none
    }

    /// One place where the text was seen.
    struct Candidate: Equatable {
        var label: String
        var frame: CGRect
        /// The whole name is the text asked for, not just part of it.
        var exact: Bool
        /// A button, link or field, as opposed to text inside one.
        var pressable: Bool
    }

    /// The single place meant, if there is one. Whole names beat partial
    /// ones; a control and the text inside it are one place.
    static func pick(_ all: [Candidate]) -> (index: Int?, count: Int) {
        let exact = all.indices.filter { all[$0].exact }
        let pool = exact.isEmpty ? Array(all.indices) : exact
        var kept: [Int] = []
        for i in pool {
            let frame = all[i].frame
            if let k = kept.firstIndex(where: {
                all[$0].frame.insetBy(dx: -2, dy: -2).contains(frame) || frame.insetBy(dx: -2, dy: -2).contains(all[$0].frame)
            }) {
                let other = all[kept[k]]
                let better = all[i].pressable != other.pressable
                    ? all[i].pressable : frame.width * frame.height < other.frame.width * other.frame.height
                if better { kept[k] = i }
            } else {
                kept.append(i)
            }
        }
        return (kept.count == 1 ? kept[0] : nil, kept.count)
    }

    struct Hit {
        var node: AXNode
        var role: String
        var candidate: Candidate
    }

    /// A front-window permission check must not also admit the contents
    /// of the app's other (possibly private or minimized) windows.
    static func matches(_ frame: CGRect?, _ window: ChatWindow) -> Bool {
        guard !window.protected, let frame else { return false }
        let box = window.frame
        return abs(box.minX - frame.minX) < 4 && abs(box.minY - frame.minY) < 4
            && abs(box.maxX - frame.maxX) < 4 && abs(box.maxY - frame.maxY) < 4
    }

    func axHits(_ key: String, window: ChatWindow) -> [Hit] {
        let root = AXNode.application(pid: window.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.6)
        var stack = root.allWindows.filter { Self.matches($0.frame, window) }
        guard stack.count == 1 else { return [] }
        var out: [Hit] = []
        var seen = 0
        while let node = stack.popLast(), seen < 4000, out.count < 60 {
            seen += 1
            let role = node.role
            if AXSearch.isSecure(role: role, subrole: node.subrole) { continue }
            if AXSearch.roles.contains(role), let frame = node.frame, frame.width > 1, frame.height > 1,
               window.frame.intersects(frame) {
                var names = [node.title, node.label, node.string("AXPlaceholderValue") ?? ""]
                if role == "AXStaticText" { names.append(String((node.value ?? "").prefix(120))) }
                var best: (label: String, exact: Bool)?
                for name in names where !name.isEmpty {
                    let k = TogetherApps.key(name)
                    if k == key {
                        best = (name, true)
                        break
                    }
                    if best == nil, k.contains(key) { best = (name, false) }
                }
                if let best {
                    let pressable = AXNode.pressRoles.contains(role) || AXNode.textRoles.contains(role)
                    out.append(Hit(node: node, role: role,
                                   candidate: Candidate(label: best.label, frame: frame, exact: best.exact, pressable: pressable)))
                }
            }
            // Text fields rarely hold more elements.
            if !AXNode.textRoles.contains(role) { stack.append(contentsOf: node.children.reversed()) }
        }
        return out
    }

    static func kind(_ role: String) -> String {
        if AXNode.textRoles.contains(role) { return "文本框" }
        switch role {
        case "AXButton", "AXMenuButton", "AXPopUpButton": return "按钮"
        case "AXLink": return "链接"
        case "AXCheckBox": return "复选框"
        case "AXRadioButton", "AXTab": return "选项"
        case "AXMenuItem", "AXMenuBarItem": return "菜单项"
        case "AXStaticText": return "文字"
        case "AXImage": return "图片"
        case "AXRow", "AXCell": return "条目"
        default: return "控件"
        }
    }

    func remember(_ node: AXNode) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let handle = nextHandle
        nextHandle += 1
        elements[handle] = node
        return handle
    }

    func element(_ handle: Int) -> AXNode? {
        lock.lock()
        defer { lock.unlock() }
        return elements[handle]
    }

    final class Words: @unchecked Sendable {
        var list: [ChatWord]?
    }

    /// Text in one window, recognised on this Mac. Runs off the main queue and gives up after a few seconds.
    static func read(_ window: ChatWindow) -> [ChatWord]? {
        let done = DispatchSemaphore(value: 0)
        let words = Words()
        Task.detached {
            words.list = try? await capture(window)
            done.signal()
        }
        guard done.wait(timeout: .now() + 4) == .success else { return nil }
        return words.list
    }

    /// The same single-window capture the table pickup uses: no display-wide picture, nothing written to disk.
    static func capture(_ window: ChatWindow) async throws -> [ChatWord] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let shared = content.windows.first(where: {
            $0.windowID == window.id && $0.owningApplication?.processID == window.pid && $0.isOnScreen
        }) else { return [] }
        let filter = SCContentFilter(desktopIndependentWindow: shared)
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.scalesToFit = true
        if #available(macOS 14.2, *) { cfg.includeChildWindows = false }
        let scale = min(2, 4096 / max(window.frame.width, window.frame.height))
        cfg.width = Int(window.frame.width * scale)
        cfg.height = Int(window.frame.height * scale)
        guard Self.displayed(ChatWindow.visible(window.pid), focused: window.frame) == window, !window.protected else { return [] }
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        return try window.words(image, in: window.bounds)
    }

    public func focusedField(in app: TogetherApp) -> TogetherSight {
        guard AXPermission.trusted else {
            return .blocked("输入需要「辅助功能」权限。请在 系统设置 > 隐私与安全性 > 辅助功能 中允许 Freefall。")
        }
        guard let window = frontWindow(app, wait: true) else { return .none }
        if window.protected { return .blocked(Self.protected(app)) }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.6)
        guard let node = root.focused, node.pid == app.pid, Self.matches(node.node(kAXWindowAttribute)?.frame, window) else { return .none }
        let secure = node.isSecure
        guard node.isText || secure else { return .none }
        let label = [node.title, node.label, node.string("AXPlaceholderValue") ?? ""].first { !$0.isEmpty } ?? ""
        return .found(TogetherTarget(label: secure ? "" : label, kind: "文本框", frame: node.frame ?? .zero, pid: app.pid,
                                     secure: secure, handle: remember(node)))
    }

    public func selectedText(in app: TogetherApp) -> (text: String?, problem: String?) {
        guard AXPermission.trusted else {
            return (nil, "读取选中的文字需要「辅助功能」权限。请在 系统设置 > 隐私与安全性 > 辅助功能 中允许 Freefall。")
        }
        guard let window = frontWindow(app, wait: true) else { return (nil, nil) }
        if window.protected { return (nil, Self.protected(app)) }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.6)
        guard let node = root.focused, node.pid == app.pid, Self.matches(node.node(kAXWindowAttribute)?.frame, window) else { return (nil, nil) }
        if node.isSecure { return (nil, "这是密码框，一起做不会读取。") }
        return (node.string(kAXSelectedTextAttribute), nil)
    }

    public func sameElement(_ a: TogetherTarget, _ b: TogetherTarget) -> Bool {
        guard let first = element(a.handle), let second = element(b.handle) else { return false }
        return CFEqual(first.element, second.element)
    }

    // MARK: - Acting

    /// The executor, aimed at this one process. Nil when the name no longer leads to it.
    func aimed(at app: TogetherApp) -> Executor? {
        let name = app.bundleID ?? app.name
        guard !name.isEmpty, Apps.find(name)?.processIdentifier == app.pid else { return nil }
        executor.targetApp = name
        return executor
    }

    /// A point of the screen as the executor takes it: a frame the size of the display, one pixel per point.
    static func aim(_ point: CGPoint) -> (mapping: Mapping, x: Int, y: Int)? {
        guard let display = Displays.containing(point) else { return nil }
        let mapping = Mapping(shotW: Int(display.widthPt), shotH: Int(display.heightPt), display: display)
        guard let p = mapping.toShot(Double(point.x), Double(point.y)) else { return nil }
        return (mapping, p.x, p.y)
    }

    private func current(_ app: TogetherApp, _ window: ChatWindow) -> Bool {
        !window.protected && frontWindow(app) == window && NSRunningApplication(processIdentifier: app.pid)?.isActive == true
    }

    static func explain(_ error: String?) -> String {
        let e = error ?? ""
        if e.contains("no_target_app") { return "目标应用已经不在了，已停下。" }
        if e.contains("permission") { return "没有「辅助功能」权限，无法操作。请在 系统设置 > 隐私与安全性 > 辅助功能 中允许 Freefall。" }
        return "这一步没有成功，已停下。"
    }

    public func press(_ target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard AXPermission.trusted else { return TogetherAct(ok: false, note: Self.explain("permission")) }
        guard target.pid == app.pid, let window = frontWindow(app), !window.protected else {
            return TogetherAct(ok: false, note: "目标窗口已变化或受保护，已停下。")
        }
        let point = CGPoint(x: target.frame.midX, y: target.frame.midY)
        guard let executor = aimed(at: app), let aim = Self.aim(point) else {
            return TogetherAct(ok: false, note: "无法确定目标位置，已停下。")
        }
        guard window.frame.contains(point), Apps.pidAt(point, excluding: [own]) == app.pid else {
            return TogetherAct(ok: false, note: "目标被别的窗口挡住了，已停下。")
        }
        let out = executor.execute(.click(x: aim.x, y: aim.y, button: .left, count: 1), mapping: aim.mapping) {
            self.current(app, window) && whileCurrent()
        }
        return TogetherAct(ok: out.ok, note: out.ok ? "" : Self.explain(out.error))
    }

    public func insert(_ text: String, into target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard AXPermission.trusted else { return TogetherAct(ok: false, note: Self.explain("permission")) }
        guard !target.secure, let executor = aimed(at: app) else {
            return TogetherAct(ok: false, note: "无法确定输入位置，已停下。")
        }
        guard let field = element(target.handle), target.pid == app.pid, let window = frontWindow(app),
              Self.matches(field.node(kAXWindowAttribute)?.frame, window) else {
            return TogetherAct(ok: false, note: "输入窗口变了，已停下。")
        }
        let out = executor.insertConfirmed(text, in: field, pid: app.pid) {
            self.current(app, window) && whileCurrent()
        }
        if out.ok { return TogetherAct(ok: true, note: "已输入，并已读回确认。") }
        if out.error == "unverified_input" {
            return TogetherAct(ok: false, note: "没能核对输入结果。请看一下文本框，我不会重复输入。")
        }
        return TogetherAct(ok: false, note: "无法向已确认的文本框安全写入。请先点好普通文本框。")
    }

    public func scroll(up: Bool, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard AXPermission.trusted else { return TogetherAct(ok: false, note: Self.explain("permission")) }
        guard let window = frontWindow(app, wait: true) else { return TogetherAct(ok: false, note: "「\(app.name)」没有显示在屏幕上的窗口。") }
        if window.protected { return TogetherAct(ok: false, note: Self.protected(app)) }
        let point = CGPoint(x: window.frame.midX, y: window.frame.midY)
        guard let executor = aimed(at: app), let aim = Self.aim(point) else {
            return TogetherAct(ok: false, note: "无法确定滚动位置，已停下。")
        }
        let out = executor.execute(.scroll(x: aim.x, y: aim.y, dx: 0, dy: up ? -400 : 400), mapping: aim.mapping) {
            self.current(app, window) && whileCurrent()
        }
        return TogetherAct(ok: out.ok, note: out.ok ? "" : Self.explain(out.error))
    }

    // MARK: - Showing

    public func mark(_ target: TogetherTarget) {
        // Only on the app the user is looking at; a frame over another app's window would point at nothing.
        guard let overlay, target.frame.width > 1, target.frame.height > 1,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return }
        overlay.model.draw(.init(shape: "rect", rect: target.frame.insetBy(dx: -4, dy: -4), color: Theme.Palette.canopy,
                                 until: BuddyModel.now + 2.5, text: nil))
    }

    public func reset() {
        lock.lock()
        elements.removeAll()
        lock.unlock()
        TogetherRunner.queue.async { [executor] in executor.releaseAll() }
    }
}
