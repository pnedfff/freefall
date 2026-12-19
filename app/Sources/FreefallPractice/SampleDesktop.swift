import Combine
import Foundation
import FreefallCore
import FreefallKit

/// The entire desktop is a small set of in-memory values. This target does
/// not link the live client, its observers, its executor or its microphone.
final class SampleDesktop: ObservableObject, TogetherWorld {
    static let browser = TogetherApp(pid: 1, name: "浏览器", bundleID: "com.google.Chrome")
    static let notes = TogetherApp(pid: 2, name: "备忘录", bundleID: "com.apple.Notes")
    static let calendar = TogetherApp(pid: 3, name: "日历", bundleID: "com.apple.iCal")
    static let editor = TogetherApp(pid: 4, name: "Antigravity", bundleID: "com.google.antigravity")
    static let selection = "周五 15:00 讨论新样稿"
    static let tabs = ["会议记录", "项目看板", "周报"]

    @Published private(set) var front = browser
    @Published private(set) var tab = tabs[0]
    @Published private(set) var highlight = ""
    @Published private(set) var pressed = ""
    @Published private(set) var written = ""
    @Published private(set) var lower = false
    /// Real marks in this simulation, in arrival order, not a scripted timeline.
    @Published private(set) var marks: [String] = []
    private(set) var markedApp: TogetherApp?

    func runningApps() -> [TogetherApp] { [Self.browser, Self.notes, Self.calendar, Self.editor] }
    func frontApp() -> TogetherApp? { front }

    func taskLocation(in app: TogetherApp) -> TogetherLocation? {
        guard runningApps().contains(app) else { return nil }
        return TogetherLocation(window: UInt32(app.pid), title: app == Self.browser ? tab : app.name)
    }

    func activate(_ app: TogetherApp) {
        guard runningApps().contains(app) else { return }
        front = app
        highlight = ""
        pressed = ""
    }

    func locate(_ text: String, in app: TogetherApp) -> TogetherSight {
        let controls: [String]
        switch app {
        case Self.calendar: controls = ["今天", "明天"]
        case Self.browser: controls = ["搜索"]
        case Self.editor: controls = ["项目"]
        default: controls = []
        }
        guard app == front, let label = controls.first(where: { TogetherApps.key($0) == TogetherApps.key(text) }) else {
            return .none
        }
        return .found(TogetherTarget(label: label, kind: "按钮", frame: .zero, pid: app.pid, handle: 21))
    }

    func focusedField(in app: TogetherApp) -> TogetherSight {
        guard app == front, app == Self.notes else { return .none }
        return .found(TogetherTarget(label: "练习笔记", kind: "文本框", frame: .zero, pid: app.pid, handle: 31))
    }

    func sameElement(_ a: TogetherTarget, _ b: TogetherTarget) -> Bool { a == b }

    func selectedText(in app: TogetherApp) -> (text: String?, problem: String?) {
        guard app == front, app == Self.browser, tab == Self.tabs[0], !lower, pressed.isEmpty else {
            return (nil, "回到「会议记录」，或点「重来」重新选择示例文字。")
        }
        return (Self.selection, nil)
    }

    func mark(_ target: TogetherTarget) {
        guard target.pid == front.pid else { return }
        highlight = target.label
        if target.kind == "按钮" {
            markedApp = front
            marks = Array(marks.suffix(2)) + [target.label]
        }
        pressed = ""
    }

    func reset() { highlight = "" }

    func selectTab(_ title: String, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        let key = TogetherApps.key(title)
        let exact = Self.tabs.filter { $0 == key }
        let matches = exact.isEmpty ? Self.tabs.filter { key.count >= 2 && $0.contains(key) } : exact
        guard app == front, app == Self.browser, matches.count == 1, whileCurrent() else {
            return TogetherAct(ok: false, note: "这里有「会议记录」「项目看板」和「周报」三个标签。", recovery: .refineTitle)
        }
        tab = matches[0]
        highlight = ""
        pressed = ""
        lower = false
        return TogetherAct(ok: true, note: "已切到「" + tab + "」。")
    }

    func press(_ target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard app == front, app.pid == target.pid, whileCurrent() else { return TogetherAct(ok: false) }
        pressed = target.label
        return TogetherAct(ok: true)
    }

    func insert(_ text: String, into target: TogetherTarget, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard app == front, app == Self.notes, target.pid == app.pid, whileCurrent() else { return TogetherAct(ok: false) }
        written = text
        return TogetherAct(ok: true, note: "已写入模拟备忘录。")
    }

    func scroll(up: Bool, in app: TogetherApp, whileCurrent: () -> Bool) -> TogetherAct {
        guard app == front, app == Self.browser, whileCurrent() else {
            return TogetherAct(ok: false, note: "请在模拟浏览器里试试滚动。")
        }
        lower = !up
        pressed = ""
        highlight = ""
        return TogetherAct(ok: true, note: up ? "已回到页面顶部。" : "已滚到页面下半部分。")
    }

    func startOver() {
        marks = []
        markedApp = nil
        front = Self.browser
        tab = Self.tabs[0]
        highlight = ""
        pressed = ""
        written = ""
        lower = false
    }
}
