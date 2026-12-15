import AppKit
import ApplicationServices
import FreefallCore

/// Local-only, fixed-purpose automation. There is deliberately no send, open-document,
/// arbitrary key press, shell command, conversation export, or model-driven action.
public final class WeChatDesktop: WeChatPicking {
    private var window: ChatWindow?
    private var expectedContact = ""
    private var cards: [(item: WeChatAttachment, card: ChatCard)] = []
    private let applicationID = "com.tencent.xinWeChat"
    private let screenVerified: Bool

    public init(screenVerified: Bool = false) { self.screenVerified = screenVerified }

    private func connect() async throws -> ChatWindow {
        try Task.checkCancellation()
        guard AXPermission.trusted, CGEventPoster.canPost else { throw PickupIssue.accessibility }
        // ScreenAccess can already have verified live ScreenCaptureKit access
        // while Core Graphics still returns a stale negative preflight result.
        guard screenVerified || CGPreflightScreenCaptureAccess() else { throw PickupIssue.capture }
        let target = applicationID
        let pid: pid_t = try await MainActor.run {
            let matches = NSRunningApplication.runningApplications(withBundleIdentifier: target)
            guard matches.count <= 1 else { throw PickupIssue.window }
            guard let app = matches.first else { return 0 }
            try Task.checkCancellation()
            if app.isHidden { _ = app.unhide() }
            if !app.isActive {
                NSApp.yieldActivation(to: app)
                _ = app.activate(options: [])
            }
            return app.processIdentifier
        }
        let owner: pid_t
        if pid == 0 {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) else { throw PickupIssue.unavailable }
            try Task.checkCancellation()
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            guard app.bundleIdentifier == target else { throw PickupIssue.unavailable }
            owner = app.processIdentifier
        } else { owner = pid }
        for _ in 0..<18 {
            try await Task.sleep(nanoseconds: 130_000_000)
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == owner else { continue }
            let windows = ChatWindow.visible(owner).filter { $0.layer == 0 && $0.frame.width >= 580 && $0.frame.height >= 350 }
            if windows.first?.protected == true { throw PickupIssue.windowPrivate }
            if let known = window {
                guard windows.first == known else { throw PickupIssue.changed }
                return known
            }
            if let win = windows.first { return win }
        }
        throw PickupIssue.window
    }

    public func find(contact: String, currentOnly: Bool, progress: @escaping (String) -> Void) async throws -> [WeChatAttachment] {
        guard WeChatForm.validContact(contact) else { throw PickupIssue.noMatch }
        cards = []
        expectedContact = ""
        window = nil
        let win = try await connect()
        if !currentOnly {
            progress("正在搜索微信联系人…")
            try await selectContact(contact, in: win)
        }
        progress("正在核对聊天标题和可见的表格…")
        var found = try await scan(name: contact, in: win)
        // Bound the search to one conversation and at most two upward scrolls.
        // "检查当前聊天" never scrolls or looks for a different contact.
        if !currentOnly {
            for _ in 0..<2 where found.isEmpty {
                progress("正在向上查找最近收到的表格…")
                let before = try await win.read(win.top)
                guard let title = ChatLayout.header(before, name: contact, width: win.frame.width) else { throw PickupIssue.wrongChat }
                try win.scrollUp(chatLeft: title.box.minX)
                try await Task.sleep(nanoseconds: 550_000_000)
                found = try await scan(name: contact, in: win)
            }
        }
        try win.verify()
        window = win
        expectedContact = contact
        for (i, card) in found.enumerated() {
            let detail = (i == 0 ? "当前画面最新一份" : "当前画面第 \(i + 1) 份") + " · " + card.size
            if let item = WeChatAttachment(name: card.name, detail: detail) { cards.append((item, card)) }
        }
        guard !cards.isEmpty else { throw PickupIssue.noFile }
        return cards.map(\.item)
    }

    private func selectContact(_ name: String, in win: ChatWindow) async throws {
        let headerImage = try await win.image()
        let initial = try win.words(headerImage, in: win.top)
        let searchStrip = try win.words(headerImage, in: CGRect(x: 40, y: 0, width: 325, height: 84))
        // A matching title alone is insufficient to disambiguate same-name contacts.
        // Only the built-in transfer helper can skip search if it is already open.
        if ChatLayout.helpers.contains(name), ChatLayout.header(initial, name: name, width: win.frame.width) != nil { return }
        let field = win.searchField()
        guard let search = ChatLayout.searchBox(searchStrip, width: win.frame.width) ?? ChatLayout.searchBox(initial, width: win.frame.width) ?? field?.frame.map({
            ChatWord("", $0.offsetBy(dx: -win.frame.minX, dy: -win.frame.minY))
        }), field?.value?.isEmpty != false else { throw PickupIssue.search }
        let prior = Set(ChatWindow.visible(win.pid).map(\.id))
        try win.click(search.center)
        try await Task.sleep(nanoseconds: 300_000_000)
        try win.verify()
        if let field {
            guard let focus = win.app.focused, CFEqual(field.element, focus.element), !field.isSecure,
                  field.value?.isEmpty != false else { throw PickupIssue.search }
        } else {
            // A placeholder can remain visible even if a click missed. For
            // custom controls require a search-specific UI before typing.
            let strip = try await win.read(CGRect(x: 0, y: 0, width: min(400, win.frame.width * 0.48), height: 175))
            var fieldReady = ChatLayout.hasSearchControls(strip)
            if !fieldReady {
                for overlay in searchPanes(in: win, prior: prior) {
                    let top = try await overlay.read(CGRect(x: 0, y: 0, width: overlay.frame.width, height: 220))
                    if ChatLayout.hasSearchControls(top) { fieldReady = true; break }
                }
            }
            guard fieldReady else { throw PickupIssue.search }
            if let focus = win.app.focused, focus.isText, focus.isSecure || (focus.frame?.minY ?? .infinity) > win.frame.minY + 85 {
                throw PickupIssue.search
            }
        }
        var held = HeldState()
        let typing = try EventPlanner.plan(.type(text: name), mapping: nil, held: &held)
        let poster = CGEventPoster()
        for event in typing {
            try win.verify()
            try poster.post(event, to: .process(win.pid))
        }
        try await Task.sleep(nanoseconds: 570_000_000)
        let choice: (ChatWindow, CGPoint)
        do { choice = try await searchResult(name, in: win, prior: prior) }
        catch PickupIssue.noMatch {
            // Some accounts show network search before the contacts arrive.
            try await Task.sleep(nanoseconds: 600_000_000)
            choice = try await searchResult(name, in: win, prior: prior)
        }
        try await Task.sleep(nanoseconds: 160_000_000)
        let latest = try await searchResult(name, in: win, prior: prior)
        guard choice.0 == latest.0,
              abs(choice.1.x - latest.1.x) < 4, abs(choice.1.y - latest.1.y) < 4 else { throw PickupIssue.changed }
        try latest.0.click(latest.1)
        try await Task.sleep(nanoseconds: 490_000_000)
    }

    private func searchPanes(in win: ChatWindow, prior: Set<CGWindowID>) -> [ChatWindow] {
        ChatWindow.visible(win.pid).filter {
            !prior.contains($0.id) && $0.frame.width >= 165 && $0.frame.width <= 600 &&
                $0.frame.height >= 80 && $0.frame.minX < win.frame.midX && $0.frame.intersects(win.frame) &&
                abs($0.frame.minY - win.frame.minY) < 130
        }
    }

    private func searchResult(_ name: String, in win: ChatWindow, prior: Set<CGWindowID>) async throws -> (ChatWindow, CGPoint) {
        try win.verify()
        let overlays = searchPanes(in: win, prior: prior)
        guard overlays.count <= 2 else { throw PickupIssue.ambiguous }
        let left = CGRect(x: 0, y: 0, width: min(375, win.frame.width * 0.45), height: win.frame.height)
        var matches = [(ChatWindow, CGPoint)]()
        for pane in overlays + [win] {
            let tokens = try await pane.read(pane == win ? left : pane.bounds)
            do {
                let candidate = try ChatLayout.result(tokens, name: name)
                matches.append((pane, candidate.center))
            } catch PickupIssue.noMatch { continue }
        }
        guard !matches.isEmpty else { throw PickupIssue.noMatch }
        guard matches.count == 1 else { throw PickupIssue.ambiguous }
        return matches[0]
    }

    private func scan(name: String, in win: ChatWindow) async throws -> [ChatCard] {
        let image = try await win.image()
        let top = try win.words(image, in: win.top)
        guard let heading = ChatLayout.header(top, name: name, width: win.frame.width) else { throw PickupIssue.wrongChat }
        let area = CGRect(x: heading.box.minX - 16, y: heading.box.maxY + 10,
                          width: win.frame.width - heading.box.minX + 16, height: win.frame.height - heading.box.maxY - 75)
        let words = try win.words(image, in: area)
        return ChatLayout.cards(words, header: heading, size: win.frame.size, allowOutgoing: ChatLayout.helpers.contains(name))
    }

    public func fetch(_ attachment: WeChatAttachment, contact: String, progress: @escaping (String) -> Void) async throws -> Data {
        guard expectedContact == contact, let win = window, let picked = cards.first(where: { $0.item == attachment }) else {
            throw PickupIssue.changed
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != win.pid {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
                throw PickupIssue.interrupted
            }
            _ = try await connect()
        }
        for attempt in 0..<2 {
            let found = try await scan(name: contact, in: win)
            guard found.count == cards.count, zip(found, cards).allSatisfy({ $0.0.stillMatches($0.1.card) }),
                  let fresh = found.first(where: { $0.stillMatches(picked.card) }) else { throw PickupIssue.changed }
            progress("正在取回已核对的附件…")
            let before = ChatWindow.visible(win.pid).map(\.id)
            let point = CGPoint(x: fresh.box.midX, y: fresh.box.midY)
            try win.click(point, button: .right)
            try await Task.sleep(nanoseconds: 230_000_000)
            try win.verify()
            let anchor = CGPoint(x: point.x + win.frame.minX, y: point.y + win.frame.minY)
            let menus = ChatWindow.visible(win.pid).filter {
                !before.contains($0.id) && $0.frame.width <= 440 && $0.frame.height >= 65 &&
                    $0.frame.insetBy(dx: -42, dy: -42).contains(anchor)
            }
            guard menus.count == 1, let menu = menus.first else { throw PickupIssue.notReady }
            let words = try await menu.read(menu.bounds)
            guard let action = ChatLayout.approvedMenuAction(in: words, allowDownload: attempt == 0) else { throw PickupIssue.notReady }
            let downloading = ["下载", "下載", "download"].contains(action.compact)
            let freshMenu = try await menu.read(menu.bounds)
            guard let verified = ChatLayout.approvedMenuAction(in: freshMenu, allowDownload: attempt == 0),
                  verified.compact == action.compact, abs(verified.box.midY - action.box.midY) < 4 else { throw PickupIssue.changed }
            let count = await MainActor.run { NSPasteboard.general.changeCount }
            try win.verify()
            try menu.click(verified.center)
            if downloading {
                progress("正在等待微信下载表格…")
                try await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            for _ in 0..<16 {
                try await Task.sleep(nanoseconds: 100_000_000)
                try win.verify()
                let url = try await MainActor.run { try Self.copiedFile(after: count, expected: attachment.name) }
                if let url {
                    // Verify the conversation once more before opening any file.
                    let top = try await win.read(win.top)
                    guard ChatLayout.header(top, name: contact, width: win.frame.width) != nil else { throw PickupIssue.wrongChat }
                    try win.verify()
                    return try Self.contents(url, expected: attachment.name, card: fresh)
                }
            }
        }
        throw PickupIssue.notReady
    }
}
