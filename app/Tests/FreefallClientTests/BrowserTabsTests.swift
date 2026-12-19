import Testing
import CoreGraphics
@testable import FreefallClient
@testable import FreefallCore

/// Synthetic browser chrome. There is no connection to a running browser.
struct MockBrowserControl: BrowserControl {
    var role: String
    var subrole = ""
    var title = ""
    var label = ""
    var children: [Self] = []
    var tabItems: [Self] = []

    static func window(_ titles: String...) -> Self {
        let tabs = titles.map { Self(role: "AXRadioButton", title: $0) }
        return Self(role: "AXWindow", children: [Self(role: "AXGroup", children: [
            Self(role: "AXTabGroup", children: tabs)
        ])])
    }
}

@Suite struct BrowserTabsTests {
    typealias Node = MockBrowserControl
    let command = "打开我浏览器的蓝鲸计划网页"
    let chrome = TogetherApp(pid: 18, name: "Google Chrome", bundleID: "com.google.Chrome")

    @Test func theTabBarWinsOverPageControlsAndPartialTitles() {
        let page = Node(role: "AXWebArea", children: [
            Node(role: "AXTabGroup", children: [Node(role: "AXRadioButton", title: "蓝鲸计划")])
        ])
        let window = Node(role: "AXWindow", children: [
            page, Node(role: "AXRadioButton", title: "蓝鲸计划"), Node(role: "AXButton", title: "蓝鲸计划"),
            Node(role: "AXTabGroup", tabItems: [Node(role: "AXRadioButton", label: "蓝鲸计划")])
        ])
        let rig = TogetherRig()
        rig.world.front = FakeTogetherWorld.notes
        rig.world.apps.append(chrome)
        rig.world.browserWindows = [.window("蓝鲸计划归档"), window]
        rig.operate()
        rig.runner.send(.typed(command))
        #expect(rig.world.acts == ["activate Google Chrome", "tab 蓝鲸计划 in Google Chrome"])
        #expect(rig.world.looks == ["Google Chrome:tab:蓝鲸计划"] && rig.asked.isEmpty)
        #expect(rig.states == [.done, .done])
    }

    @Test func uniqueKeywordInExistingTitleOnly() {
        let rig = TogetherRig()
        rig.world.apps.append(chrome)
        rig.world.browserWindows = [.window("工作台 · 蓝鲸计划 – 测试", "周报")]
        rig.operate()
        rig.runner.send(.typed(command))
        #expect(rig.world.acts == ["tab 工作台 · 蓝鲸计划 – 测试 in Safari"])
        #expect(rig.states == [.done, .done])
    }

    @Test func noTabAmbiguousOrUnreadableDoesNotContinue() {
        for windows: [Node] in [[], [.window("日程")], [.window("蓝鲸计划"), .window("蓝鲸计划")],
                                [.window("蓝鲸计划 A", "蓝鲸计划 B")],
                                [Node(role: "AXWindow", children: [Node(role: "AXWebArea", children: [.window("蓝鲸计划")])])]] {
            let rig = TogetherRig()
            rig.world.browserWindows = windows
            rig.operate()
            rig.runner.send(.typed(command + "，然后向下滚动"))
            #expect(rig.world.acts.isEmpty && rig.asked.isEmpty)
            #expect(rig.states == [.done, .failed, .dropped])
        }
    }

    @Test func waitForFinalTitleAndRespectInterruption() {
        let rig = TogetherRig()
        rig.world.browserWindows = [.window("蓝鲸计划", "蓝鲸周报")]
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.say(command)
        rig.fire(Together.settleSeconds)
        #expect(rig.world.acts.isEmpty && rig.world.looks.isEmpty)
        rig.say("打开我浏览器的蓝鲸周报网页", whole: true)
        #expect(rig.world.acts == ["tab 蓝鲸周报 in Safari"])
        let cancel = TogetherRig()
        cancel.world.browserWindows = [.window("蓝鲸计划")]
        cancel.operate()
        // The real tab lookup runs off the main event drain.
        cancel.deferring = true
        cancel.world.beforeInput = { [weak cancel] in cancel?.runner.send(.pause) }
        cancel.runner.send(.typed(command))
        #expect(cancel.deferred.count == 1)
        cancel.runDeferred()
        #expect(cancel.world.acts.isEmpty && cancel.s.phase == .paused)
    }

    @Test func previewAndLateWorkNeverSelect() {
        let rig = TogetherRig()
        rig.world.browserWindows = [.window("蓝鲸计划")]
        rig.runner.send(.front(rig.world.front))
        rig.runner.send(.typed(command))
        #expect(rig.world.acts.isEmpty && rig.world.looks.isEmpty)
        #expect(rig.states == [.done, .done])
        rig.operate()
        rig.deferring = true
        rig.runner.send(.typed(command))
        #expect(rig.deferred.count == 1)
        rig.runner.send(.stop)
        rig.runDeferred()
        #expect(rig.world.acts.isEmpty && rig.world.looks.isEmpty)
    }

    @Test func neverAcceptAnIncompleteScanOrStaleTarget() {
        var checks = 0
        let result = BrowserTabs.select("蓝鲸计划", windows: [Node.window("蓝鲸计划")], whileCurrent: {
            checks += 1
            return checks < 5
        }) { _, _, _ in Issue.record("Selected a stale target"); return TogetherAct(ok: true) }
        #expect(!result.ok)
        let crowded = Node(role: "AXWindow", children: Array(repeating: Node(role: "AXGroup"), count: 1201))
        let limited = BrowserTabs.select("蓝鲸计划", windows: [Node.window("蓝鲸计划"), crowded], whileCurrent: { true }) {
            _, _, _ in Issue.record("Chose a target without ruling out ambiguity"); return TogetherAct(ok: true)
        }
        #expect(!limited.ok)
    }

    @Test func sharingUnknownDoesNotMasqueradeAsProtectionOrAllowARead() {
        let safari = FakeTogetherWorld.safari
        var window = ChatWindow(pid: safari.pid, id: 41, frame: .zero, layer: 0)
        #expect(!ChatWindow.knownSharing(nil) && !ChatWindow.knownSharing(-1))
        #expect(ChatWindow.knownSharing(0) && ChatWindow.knownSharing(1) && ChatWindow.knownSharing(2))
        #expect(TogetherMac.tabBarrier(safari, window: window, screenAllowed: false) == nil)
        window.sharingReported = false
        let missing = TogetherMac.tabBarrier(safari, window: window, screenAllowed: true)
        #expect(missing?.ok == false && missing?.recovery == .checkScreen)
        window.sharingReported = true
        window.protected = true
        let hidden = TogetherMac.tabBarrier(safari, window: window, screenAllowed: true)
        #expect(hidden?.ok == false && hidden?.recovery == nil && hidden?.note.contains("未共享") == true)
        let redacted = TogetherMac.tabBarrier(safari, window: window, screenAllowed: false)
        #expect(redacted?.recovery == .checkScreen && redacted?.note.contains("未共享") == false)
    }

    @Test func checkingScreenAccessCannotRestoreDroppedCommands() throws {
        let rig = TogetherRig()
        let safari = FakeTogetherWorld.safari
        let window = ChatWindow(pid: safari.pid, id: 42, frame: .zero, layer: 0, protected: true)
        rig.world.tabProblem = TogetherMac.tabBarrier(safari, window: window, screenAllowed: false)
        rig.operate()
        rig.runner.send(.typed("打开 Safari 里的蓝鲸计划标签页，然后输入 不得重试的内容"))
        #expect(rig.states == [.done, .failed, .dropped] && rig.s.hint == .checkScreen)
        let draft = try #require(rig.s.tabRetry)
        #expect(TogetherParser.parse(draft, voice: false).map(\.phrase) ==
            [.step(.switchApp("Safari")), .step(.browserTab("蓝鲸计划"))])
        #expect(rig.world.looks.isEmpty && rig.world.acts.isEmpty && rig.asked.isEmpty)
        rig.world.tabProblem = nil
        rig.world.browserWindows = [.window("蓝鲸计划")]
        rig.runner.send(.typed(draft))
        #expect(rig.world.acts == ["tab 蓝鲸计划 in Safari"] && rig.asked.isEmpty)
        #expect(rig.s.tabRetry == nil)
    }

    @Test func spokenTitleRepairCannotResurrectDroppedActions() {
        let rig = TogetherRig()
        rig.world.browserWindows = [.window("蓝鲸计划一期", "蓝鲸计划二期")]
        rig.operate()
        rig.runner.send(.typed("打开浏览器的蓝鲸计划网页，然后向下滚动，再切到备忘录，输入 私有草稿"))
        #expect(rig.states == [.done, .failed, .dropped, .dropped, .dropped])
        rig.runner.send(.mic(.granted))
        rig.say("改成蓝鲸计划二期", whole: true)
        #expect(rig.world.acts == ["tab 蓝鲸计划二期 in Safari"])
        #expect(rig.states == [.done, .done, .dropped, .dropped, .dropped])
        #expect(rig.asked.isEmpty && rig.world.front == FakeTogetherWorld.safari)
    }

}
