import Foundation
import Testing
@testable import FreefallCore
@testable import FreefallClient

/// Whole conversations, including the cumulative and revised callbacks the
/// speech recognizer actually produces. No system input or microphone.
@Suite struct TogetherFlowTests {
    let calendar = FakeTogetherWorld.calendar
    let notes = FakeTogetherWorld.notes

    @Test func changeTheTargetPauseAndResumeOnAnotherWindow() throws {
        let rig = TogetherRig()
        rig.world.front = notes
        rig.world.show("今天", in: calendar)
        rig.world.show("明天", in: calendar)
        rig.operate()
        rig.runner.send(.mic(.granted))
        rig.say("切到日历")
        rig.fire(Together.settleSeconds)
        #expect(rig.world.acts == ["activate 日历"]) // Still speaking
        rig.say("切到日历然后查找今天")
        rig.say("切到日历然后查找今天", whole: true)
        #expect(rig.s.items.last?.step == .find("今天"))
        rig.say("不是今天")
        rig.say("不是今天改成明天", whole: true)
        #expect(rig.s.items.last?.step == .find("明天"))
        rig.say("点它", whole: true)
        let prior = try #require(rig.s.confirm)
        #expect(prior.summary.contains("明天"))
        rig.say("等一下")
        #expect(rig.s.phase == .paused)
        rig.runner.send(.confirm(generation: prior.generation, id: prior.id, approved: true))
        rig.say("等一下", whole: true)
        #expect(rig.world.acts == ["activate 日历"])
        rig.world.show("明天", in: calendar, x: 230)
        rig.say("继续", whole: true)
        let next = try #require(rig.s.confirm)
        #expect(next.generation != prior.generation)
        rig.approve()
        #expect(rig.world.acts == ["activate 日历", "press 明天 @230 in 日历"])
        #expect(rig.s.listening)
    }

    @Test func manualTakeoverDisarmsAnOutstandingConfirmation() throws {
        let rig = TogetherRig()
        rig.operate()
        rig.world.show("明天", in: calendar)
        rig.runner.send(.typed("切到日历，点击明天"))
        let old = try #require(rig.s.confirm)
        rig.runner.send(.userInput)
        rig.runner.send(.confirm(generation: old.generation, id: old.id, approved: true))
        #expect(rig.s.phase == .paused && rig.s.confirm == nil)
        #expect(rig.world.acts == ["activate 日历"])
    }

    @Test func pendingClickDoesNotTreatPoliteSpeechOrAShortPartialAsConsent() {
        for phrase in ["好的", "可以", "确定", "是的", "确认一下这是什么", "确认然后等一下"] {
            let rig = TogetherRig()
            rig.operate()
            rig.world.show("明天", in: calendar)
            rig.runner.send(.typed("切到日历，点击明天"))
            rig.runner.send(.mic(.granted))
            rig.say("确认")
            rig.fire(Together.settleSeconds)
            #expect(rig.world.acts == ["activate 日历"])
            rig.say(phrase, whole: true)
            #expect(rig.world.acts == ["activate 日历"], Comment(rawValue: phrase))
        }
    }
}

extension TogetherFlowTests {
    @Test func interruptionInTheLastNativeLookupWins() {
        let rig = TogetherRig()
        rig.world.front = calendar
        rig.world.show("明天", in: calendar)
        rig.operate()
        rig.runner.send(.typed("点击明天"))
        rig.deferring = true
        rig.approve()
        rig.world.beforeInput = { [weak rig] in rig?.runner.send(.pause) }
        rig.runDeferred()
        #expect(rig.world.acts.isEmpty && rig.s.phase == .paused)
    }

    @Test func onlyAnExactButtonMayBeClicked() {
        let rig = TogetherRig()
        rig.world.front = calendar
        rig.operate()
        for title in ["今天的会议", "发 送", "S E N D"] {
            rig.world.shown[calendar.pid] = ["今天": TogetherTarget(label: title, kind: "文字",
                frame: CGRect(x: 10, y: 10, width: 110, height: 26), pid: calendar.pid)]
            rig.runner.send(.typed("点击今天"))
            #expect(rig.s.confirm == nil && rig.s.items.last?.state == .failed)
        }
        #expect(rig.world.acts.isEmpty)
    }

    @Test func protectedAndOtherWindowsAreNotEligible() {
        let box = CGRect(x: 30, y: 40, width: 650, height: 500)
        var win = ChatWindow(pid: 1, id: 15, frame: box, layer: 0)
        #expect(TogetherMac.matches(box, win))
        #expect(!TogetherMac.matches(box.offsetBy(dx: 100, dy: 0), win))
        #expect(!TogetherMac.matches(nil, win))
        win.protected = true
        #expect(!TogetherMac.matches(box, win))
    }

    @Test func switchingDoesNotUseTheAppThumbnailOrAnAmbiguousWindow() {
        let rect = CGRect(x: 1257, y: 611, width: 360, height: 235)
        let window = ChatWindow(pid: 1, id: 15, frame: rect, layer: 0)
        var thumbnail = ChatWindow(pid: 1, id: 16, frame: .init(x: 16, y: 1135, width: 94, height: 117), layer: 0)
        #expect(TogetherMac.displayed([], focused: rect) == nil)
        #expect(TogetherMac.displayed([thumbnail], focused: rect) == nil)
        #expect(TogetherMac.displayed([thumbnail, window], focused: rect) == window)
        #expect(TogetherMac.displayed([window, window], focused: rect) == nil)
        thumbnail.protected = true
        #expect(TogetherMac.displayed([thumbnail, window], focused: rect)?.protected == true)
    }

    @Test func stageManagerCanIdentifyOnlyTheOriginalThumbnailForActivation() throws {
        // Sizes observed on macOS: real AX window vs its inactive strip tile.
        let rect = CGRect(x: 1082, y: 613, width: 316, height: 212)
        let saved = try #require(TogetherLocation(window: 42, title: "日程"))
        let tile = ChatWindow(pid: 7, id: 42, frame: CGRect(x: 16, y: 624, width: 92, height: 97), layer: 0)
        func candidate(_ windows: [ChatWindow]) -> ChatWindow? {
            TogetherMac.returnThumbnail(windows, pid: 7, saved: saved, focused: rect)
        }
        #expect(candidate([tile]) == tile)
        #expect(TogetherMac.displayed([tile], focused: rect) == nil)
        #expect(!TogetherMac.matches(rect, tile))
        #expect(candidate([]) == nil && candidate([tile, tile]) == nil)
        let wrong = [
            ChatWindow(pid: 8, id: 42, frame: tile.frame, layer: 0),
            ChatWindow(pid: 7, id: 43, frame: tile.frame, layer: 0),
            ChatWindow(pid: 7, id: 42, frame: tile.frame, layer: 0, sharingReported: false),
            ChatWindow(pid: 7, id: 42, frame: tile.frame, layer: 0, protected: true),
            ChatWindow(pid: 7, id: 42, frame: tile.frame, layer: 1),
            ChatWindow(pid: 7, id: 42, frame: rect.offsetBy(dx: 10, dy: 0), layer: 0),
            ChatWindow(pid: 7, id: 42, frame: CGRect(x: 16, y: 624, width: 92, height: rect.height), layer: 0)
        ]
        for changed in wrong {
            #expect(candidate([changed]) == nil)
        }
    }

    @Test func fullInputIsReviewableAndASelectionCannotInjectReturn() throws {
        let rig = TogetherRig()
        rig.operate()
        let text = String(repeating: "正文", count: 25) + "最后一段"
        rig.world.focus[notes.pid] = TogetherTarget(label: "编辑", kind: "文本框", frame: .zero, pid: notes.pid, handle: 4)
        rig.world.selected[FakeTogetherWorld.safari.pid] = text
        rig.runner.send(.typed("把选中的文字放到备忘录"))
        let c = try #require(rig.s.confirm)
        #expect(c.summary.contains(text))
        rig.runner.send(.stop)
        rig.world.selected[notes.pid] = "内容\n回车"
        rig.runner.send(.typed("把选中的文字放到备忘录"))
        #expect(rig.s.confirm == nil && rig.s.items.last?.state == .failed)
        #expect(!rig.world.acts.contains { $0.hasPrefix("insert") })
    }
}
