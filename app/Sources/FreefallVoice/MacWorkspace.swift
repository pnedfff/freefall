import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore

@MainActor
final class MacWorkspace: VoiceWorkspace {
    private let world: TogetherMac
    private let overlay: OverlayController
    private var marked = false
    private let fileManager = FileManager.default

    init() {
        overlay = OverlayController()
        overlay.model.visible = false
        world = TogetherMac(overlay: overlay)
    }

    var current: TogetherApp? { world.frontApp() }
    var spokenNames: [String] {
        Array(world.runningApps().map(\.name).filter { !$0.isEmpty && $0.count <= 36 }.prefix(96))
    }
    func reset() { world.reset() }

    private func destination(_ text: String) throws -> URL {
        let key = TogetherApps.key(text)
        guard !key.isEmpty, text.count < 50,
              text.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:.~")) == nil,
              !["终端", "terminal", "iterm", "脚本编辑器", "scripteditor", "快捷指令", "shortcuts", "控制台"].contains(key)
        else { throw MindFailure.message("请说出应用的名称。") }
        for bundle in VoiceDestination.bundles[key] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) { return url }
        }
        // Only bundle names, never a file, arbitrary URL, argument or script.
        var found = [URL]()
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            let dir = URL(fileURLWithPath: folder)
            for url in (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                             options: [.skipsHiddenFiles])) ?? [] where url.pathExtension == "app" {
                guard TogetherApps.key(url.deletingPathExtension().lastPathComponent) == key,
                      let ident = Bundle(url: url)?.bundleIdentifier, ident != Bundle.main.bundleIdentifier else { continue }
                found.append(url)
            }
        }
        guard found.count == 1 else {
            throw MindFailure.message(found.isEmpty ? "没找到「\(text)」。请告诉我本机上的应用名。" : "有多个同名应用，请先打开要用的那个。")
        }
        return found[0]
    }

    private func wake(_ app: TogetherApp, ticket: TurnPermit) async throws {
        try ticket.check()
        guard world.runningApps().contains(app) else { throw MindFailure.message("目标应用已退出。") }
        if current != app { world.activate(app) }
        for _ in 0..<45 {
            try ticket.check()
            if current == app { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        throw MindFailure.message("没有切到「\(app.name)」，后续操作已停止。")
    }

    private func open(_ text: String, ticket: TurnPermit) async throws -> String {
        if let running = try VoiceDestination.exact(text, in: world.runningApps(), front: current) {
            try await wake(running, ticket: ticket)
            return "已切到\(running.name)"
        }
        let url = try destination(text)
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.addsToRecentItems = false
        cfg.activates = true
        try ticket.check()
        let launched = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
        guard launched.bundleURL?.standardizedFileURL == url.standardizedFileURL,
              let app = world.runningApps().first(where: { $0.pid == launched.processIdentifier }) else {
            throw MindFailure.message("请确认「\(text)」已准备好。")
        }
        try await wake(app, ticket: ticket)
        return "已打开\(app.name)"
    }

    func restore(_ review: VoiceReview, ticket: TurnPermit) async throws {
        guard let app = review.app, let location = review.location, world.runningApps().contains(app) else {
            throw MindFailure.message("找不到刚才的窗口，请重新指定目标。")
        }
        try ticket.check()
        let w = world
        let valid = await Task.detached { ticket.current && w.canReactivate(app, at: location) }.value
        guard valid else { throw MindFailure.message("原文档已变，暂不切回。") }
        try await wake(app, ticket: ticket)
        let shown = await Task.detached { w.taskLocation(in: app) }.value
        guard shown == location && current == app else { throw MindFailure.message("原窗口没有恢复，已停下。") }
    }

    func execute(_ step: VoiceStep, material: String, target: TogetherApp?, ticket: TurnPermit) async throws -> WorkspaceResult {
        try ticket.check()
        switch step.op {
        case .open: return .done(try await open(step.arg, ticket: ticket))
        case .by, .vol, .light, .dark, .theme, .play, .pause, .next, .prev:
            if step.op == .vol, let n = Int(step.arg), n > 60 {
                return .review(VoiceReview(step: step, app: nil, location: nil, element: nil,
                                           text: "系统音量将调到 \(n)%", title: "确认调高音量？"))
            }
            return .done(try await setting(step, ticket: ticket))
        default: break
        }
        guard let app = target, current == app else { throw MindFailure.message("前台应用已变化，请再说一次。") }
        guard AXPermission.trusted else { throw MindFailure.message("需要辅助功能权限。请点设置，在系统中允许 Freefall 随声。") }
        let w = world
        if [.copy, .sel, .page].contains(step.op), VoiceBoundary.riskySurface(app.name) ||
            VoiceBoundary.riskySurface(app.bundleID ?? "") {
            throw MindFailure.message("这里不自动读取。请直接告诉我要处理的文字。")
        }
        if step.op == .tab {
            let browser: TogetherApp
            if let named = step.browser, TogetherApps.key(named) != "浏览器" {
                guard let match = try VoiceDestination.exact(named, in: w.runningApps(), front: app),
                      TogetherApps.isBrowser(match), current == app else {
                    throw MindFailure.message("请先打开目标浏览器。")
                }
                try await wake(match, ticket: ticket)
                browser = match
            } else if TogetherApps.isBrowser(app) { browser = app }
            else {
                guard case .one(let match) = TogetherApps.browser(running: w.runningApps(), front: app) else {
                    throw MindFailure.message("请先打开或切到要找标签的浏览器。")
                }
                guard current == app else { throw MindFailure.interrupted }
                try await wake(match, ticket: ticket)
                browser = match
            }
            let outcome = await Task.detached {
                w.selectTab(step.arg, in: browser) { ticket.current && Self.foremost(browser) }
            }.value
            guard outcome.ok else { throw MindFailure.message(outcome.note) }
            return .done(outcome.note)
        }
        let (outcome, targetToMark) = try await Task.detached(priority: .userInitiated) { () throws -> (WorkspaceResult, TogetherTarget?) in
            guard ticket.current, Self.foremost(app), let bound = w.taskLocation(in: app) else {
                throw MindFailure.message("无法核对窗口。请确认屏幕录制已授权，且目标窗口可见。")
            }
            let fresh = { ticket.current && Self.foremost(app) && w.taskLocation(in: app) == bound && ticket.current }
            guard fresh() else { throw MindFailure.interrupted }
            switch step.op {
            case .page:
                let (text, reason) = w.voicePage(app, at: bound) { ticket.current && Self.foremost(app) }
                guard let text, !text.isEmpty, fresh() else { throw MindFailure.message(reason ?? "没能读取这个页面。") }
                return (.material(text), nil)
            case .sel, .copy:
                let result = w.selectedText(in: app)
                guard let text = result.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, fresh() else {
                    throw MindFailure.message(result.problem ?? "请在目标窗口选中一段文字，再说要怎么处理。")
                }
                guard text.count <= 12000 else { throw MindFailure.message("这段选区较长，请先选取要处理的部分。") }
                return (.material(text), nil)
            case .up, .down:
                let times = max(1, min(Int(step.arg) ?? 1, 3))
                for i in 0..<times {
                    if i > 0 { try await Task.sleep(nanoseconds: 180_000_000) }
                    guard fresh() else { throw MindFailure.interrupted }
                    let result = w.scroll(up: step.op == .up, in: app, whileCurrent: fresh)
                    guard result.ok else { throw MindFailure.message(result.note) }
                }
                return (.done((step.op == .up ? "向上" : "向下") + "滚动" + (times > 1 ? " \(times) 次" : "")), nil)
            case .find, .click:
                guard step.op == .find || !TogetherSafety.sensitive(step.arg) else { throw MindFailure.message(TogetherSafety.refusal) }
                let sight = w.locate(step.arg, in: app)
                guard fresh() else { throw MindFailure.interrupted }
                switch sight {
                case .blocked(let error): throw MindFailure.message(error)
                case .many: throw MindFailure.message("找到了多处「\(step.arg)」，请说得再具体一些。")
                case .none: throw MindFailure.message("在\(app.name)没找到「\(step.arg)」。")
                case .found(let t):
                    guard !t.secure, t.pid == app.pid else { throw MindFailure.interrupted }
                    if step.op == .find { return (.done("找到了「\(t.label)」"), t) }
                    guard !TogetherSafety.sensitive(t.label), TogetherApps.key(t.label) == TogetherApps.key(step.arg) else {
                        throw MindFailure.message("没有唯一匹配的安全按钮，未点击。")
                    }
                    return (.review(VoiceReview(step: step, app: app, location: bound, element: t,
                                               text: t.label, title: "在\(app.name)点击？")), t)
                }
            case .put, .dir:
                let text = step.op == .put ? material : step.arg
                guard Self.canType(text, in: app) else { throw MindFailure.message("此处不自动写入。请在结果卡里核对文稿。") }
                guard case .found(let field) = w.focusedField(in: app), !field.secure, field.handle != 0,
                      field.pid == app.pid, fresh() else { throw MindFailure.message("请先点一下目标输入框，再说「写到这里」。") }
                return (.review(VoiceReview(step: step, app: app, location: bound, element: field, text: text,
                                            title: "写入\(app.name)？")), nil)
            default: throw MindFailure.badReply
            }
        }.value
        try ticket.check()
        guard app == current else { throw MindFailure.interrupted }
        if let t = targetToMark {
            if !marked { overlay.show(); marked = true }
            world.mark(t)
        }
        return outcome
    }

    nonisolated private static func foremost(_ app: TogetherApp) -> Bool {
        guard let running = NSRunningApplication(processIdentifier: app.pid) else { return false }
        return !running.isTerminated && running.isActive && running.bundleIdentifier == app.bundleID
    }

    nonisolated private static func canType(_ text: String, in app: TogetherApp) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= CommandParser.maxTypeChars,
              text.rangeOfCharacter(from: CharacterSet.controlCharacters) == nil else { return false }
        let id = (app.bundleID ?? "").lowercased()
        return !["terminal", "iterm", "scripteditor", "shortcuts", "keychain", "bitwarden", "password", "warp-terminal",
                 "alacritty", "ghostty", "vscode", "visualstudio", "xcode"].contains(where: id.contains)
    }

    func apply(_ review: VoiceReview, ticket: TurnPermit) async throws -> String {
        try ticket.check()
        if review.step.op == .vol { return try await setting(review.step, ticket: ticket) }
        guard let app = review.app, current == app, let location = review.location, let old = review.element else {
            throw MindFailure.message("窗口已切换，刚才的确认已失效。")
        }
        let w = world
        return try await Task.detached(priority: .userInitiated) {
            let current = { ticket.current && Self.foremost(app) && w.taskLocation(in: app) == location && ticket.current }
            guard current() else { throw MindFailure.interrupted }
            let result: TogetherAct
            if review.step.op == .click {
                guard !TogetherSafety.sensitive(review.text), case .found(let t) = w.locate(review.text, in: app),
                      !t.secure, t.pid == app.pid, t.label == old.label,
                      old.handle == 0 ? (t.handle == 0 && old.frame == t.frame) : w.sameElement(old, t),
                      current() else { throw MindFailure.message("按钮已变化，请重新指定。") }
                result = w.press(t, in: app, whileCurrent: current)
            } else {
                guard [.put,.dir].contains(review.step.op), Self.canType(review.text, in: app),
                      case .found(let field) = w.focusedField(in: app), !field.secure,
                      w.sameElement(old, field), current() else { throw MindFailure.message("输入框已变化，未写入。") }
                result = w.insert(review.text, into: field, in: app, whileCurrent: current)
            }
            guard result.ok else { throw MindFailure.message(result.note) }
            return review.step.op == .click ? "已点击「\(review.text)」" : "已写入\(app.name)"
        }.value
    }
}
