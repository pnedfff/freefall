import AppKit
import ApplicationServices
import FreefallCore

/// The reader has no interface for loading a URL, typing, or reading page text.
protocol BrowserControl {
    var role: String { get }
    var subrole: String { get }
    var title: String { get }
    var label: String { get }
    var children: [Self] { get }
    var tabItems: [Self] { get }
}

extension AXNode: BrowserControl {
    var tabItems: [AXNode] {
        guard let tabs = attr(kAXTabsAttribute) as? [AXUIElement] else { return [] }
        return tabs.map(AXNode.init)
    }
}

enum BrowserTabs {
    static let stopped = TogetherAct(ok: false, note: "标签或窗口变了，已停下。")

    /// Native tab bars expose radio buttons on macOS. A radio button in
    /// the page itself is never a browser tab. Do not descend into AXWebArea.
    static func isTab<Node: BrowserControl>(_ node: Node, inStrip: Bool) -> Bool {
        switch node.role {
        case "AXTab": return true
        case "AXRadioButton": return inStrip || node.subrole == "AXTabButton"
        case "AXButton": return node.subrole == "AXTabButton"
        default: return false
        }
    }

    static func name<Node: BrowserControl>(_ node: Node) -> String {
        let title = node.title
        return title.isEmpty ? node.label : title
    }

    static func select<Node: BrowserControl>(
        _ title: String, windows: [Node], whileCurrent: () -> Bool,
        activate: (_ window: Node, _ tab: Node, _ name: String) -> TogetherAct
    ) -> TogetherAct {
        let key = TogetherApps.key(title)
        guard !key.isEmpty else { return TogetherAct(ok: false, note: "请说出标签页标题。") }
        var exact: [(Node, Node, String)] = [], partial: [(Node, Node, String)] = []
        var remaining = 1200
        var sawTab = false
        for window in windows {
            var queue = [(window, false)]
            while let (node, inStrip) = queue.popLast() {
                guard whileCurrent() else { return stopped }
                guard remaining > 0 else {
                    return TogetherAct(ok: false, note: "没能核对所有标签。请先切到目标窗口。")
                }
                remaining -= 1
                if isTab(node, inStrip: inStrip) {
                    sawTab = true
                    let name = Self.name(node)
                    let normalized = TogetherApps.key(name)
                    if normalized == key { exact.append((window, node, name)) }
                    else if key.count >= 2, normalized.contains(key) { partial.append((window, node, name)) }
                    continue
                }
                switch node.role {
                case "AXTabGroup":
                    let tabs = node.tabItems
                    queue += (tabs.isEmpty ? node.children : tabs).map { ($0, true) }
                case "AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup", "AXScrollArea", "AXRadioGroup":
                    queue += node.children.map { ($0, inStrip) }
                default: break
                }
            }
        }
        let matches = exact.isEmpty ? partial : exact
        guard !matches.isEmpty else {
            let note = sawTab ? "未找到「" + Together.short(title) + "」标签。请换个标题关键词。"
                              : "浏览器没有提供可用的标签栏。请先显示目标窗口和标签栏。"
            return TogetherAct(ok: false, note: note, recovery: sawTab ? .refineTitle : nil)
        }
        guard matches.count == 1, let (window, tab, name) = matches.first else {
            return TogetherAct(ok: false, note: "有 " + String(matches.count) + " 个匹配的标签。请说更完整的标题。", recovery: .refineTitle)
        }
        guard whileCurrent(), self.name(tab) == name else { return stopped }
        return activate(window, tab, name)
    }
}

extension TogetherMac {
    /// A missing sharing field and a redacted zero cannot tell us that
    /// the browser requested protection. Neither allows reading the tab bar.
    static func tabBarrier(_ app: TogetherApp, window: ChatWindow, screenAllowed: @autoclosure () -> Bool) -> TogetherAct? {
        guard !window.sharingReported || window.protected else { return nil }
        if window.sharingReported && screenAllowed() {
            return TogetherAct(ok: false, note: Self.protected(app, screenAllowed: true))
        }
        return TogetherAct(ok: false, note: "无法核实浏览器窗口的共享状态。", recovery: .checkScreen)
    }

    public func selectTab(_ title: String, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard whileCurrent(), TogetherApps.isBrowser(app), let executor = aimed(at: app) else { return BrowserTabs.stopped }
        guard AXPermission.trusted else { return TogetherAct(ok: false, note: ControlAccess.Missing.accessibility.message) }
        guard let window = frontWindow(app, wait: true) else {
            return TogetherAct(ok: false, note: "没有可用的浏览器窗口。请把目标窗口移到当前桌面。")
        }
        if let problem = Self.tabBarrier(app, window: window, screenAllowed: CGPreflightScreenCaptureAccess()) {
            return problem
        }
        guard whileCurrent(), NSRunningApplication(processIdentifier: app.pid)?.isActive == true else {
            return BrowserTabs.stopped
        }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.4)
        let visible = ChatWindow.visible(app.pid).filter { $0.layer == 0 && !$0.protected }
        guard visible.contains(window) else { return BrowserTabs.stopped }
        if let unknown = visible.first(where: { !$0.sharingReported }),
           let problem = Self.tabBarrier(app, window: unknown, screenAllowed: false) { return problem }
        let windows = root.allWindows.filter { node in
            guard node.pid == app.pid, (node.attr(kAXMinimizedAttribute) as? NSNumber)?.boolValue != true,
                  let frame = node.frame else { return false }
            return visible.filter { Self.matches(frame, $0) }.count == 1
        }
        // A partial inventory can turn duplicate tab titles into a false unique match.
        guard windows.count == visible.count, visible.allSatisfy({ candidate in
            windows.filter { Self.matches($0.frame, candidate) }.count == 1
        }) else {
            return TogetherAct(ok: false, note: "无法区分浏览器窗口。请把目标窗口与其他窗口错开，再试一次。")
        }
        return BrowserTabs.select(title, windows: windows, whileCurrent: whileCurrent) { parent, tab, name in
            guard let frame = parent.frame, let destination = visible.first(where: { Self.matches(frame, $0) }) else {
                return BrowserTabs.stopped
            }
            return executor.selectBrowserTab(tab, title: name, in: parent, pid: app.pid, ready: {
                self.frontWindow(app) == destination
            }, current: {
                guard whileCurrent(), NSRunningApplication(processIdentifier: app.pid)?.isActive == true else { return false }
                return ChatWindow.visible(app.pid).contains(destination) && whileCurrent()
            })
        }
    }
}

private extension Executor {
    /// Focus an existing browser tab through its native control. Never
    /// synthesize a coordinate click or fall back to a browser search.
    func selectBrowserTab(_ tab: AXNode, title: String, in window: AXNode, pid: pid_t,
                          ready: () -> Bool, current: () -> Bool) -> TogetherAct {
        func sameTab() -> Bool {
            guard tab.pid == pid, window.pid == pid, BrowserTabs.isTab(tab, inStrip: true),
                  let parent = tab.node(kAXWindowAttribute), CFEqual(parent.element, window.element) else { return false }
            return BrowserTabs.name(tab) == title
        }
        func selected() -> Bool {
            (tab.attr(kAXSelectedAttribute) as? NSNumber)?.boolValue == true ||
                (tab.attr(kAXValueAttribute) as? NSNumber)?.boolValue == true
        }
        guard mode == .background, pid != ownPID, current(), sameTab() else { return BrowserTabs.stopped }
        if !ready() {
            guard current(), window.perform(kAXRaiseAction) else { return BrowserTabs.stopped }
            for _ in 0..<12 {
                guard current() else { return BrowserTabs.stopped }
                if ready() { break }
                Thread.sleep(forTimeInterval: 0.04)
            }
        }
        guard ready(), sameTab(), current() else { return BrowserTabs.stopped }
        if !selected() {
            if tab.actions.contains(kAXPressAction) {
                guard current(), tab.perform(kAXPressAction) else { return BrowserTabs.stopped }
            } else {
                guard tab.role == "AXRadioButton", tab.isSettable(kAXValueAttribute),
                      current(), tab.set(kAXValueAttribute, kCFBooleanTrue) else { return BrowserTabs.stopped }
            }
        }
        for _ in 0..<12 {
            guard current(), sameTab() else { return BrowserTabs.stopped }
            if selected(), ready() {
                return TogetherAct(ok: true, note: "已切到「" + Together.short(title) + "」。")
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        return TogetherAct(ok: false, note: "没能确认标签已选中，后续步骤已停止。")
    }
}
