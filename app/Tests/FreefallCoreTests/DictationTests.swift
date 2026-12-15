import Testing
@testable import FreefallCore

@Suite struct DictationTests {
    typealias Effect = Dictation.Effect

    /// A dictation that is recording after one granted press.
    func recording() -> Dictation {
        var d = Dictation()
        let out = d.handle(.press(.granted))
        #expect(out == [.startRecording(token: d.token)])
        #expect(d.phase == .recording)
        return d
    }

    func opensMicrophone(_ effects: [Effect]) -> Bool {
        effects.contains { if case .startRecording = $0 { return true }; return false }
    }

    // MARK: - Access

    @Test func accessNeedsBothPermissionsAndOnDeviceSupport() {
        func access(_ s: Dictation.Auth, _ m: Dictation.Auth, declared: Bool = true, onDevice: Bool = true) -> Dictation.Access {
            Dictation.access(speech: s, microphone: m, declared: declared, onDevice: { onDevice })
        }
        #expect(access(.granted, .granted) == .granted)
        #expect(access(.undetermined, .undetermined) == .undetermined)
        #expect(access(.granted, .undetermined) == .undetermined)
        #expect(access(.undetermined, .granted) == .undetermined)
        #expect(access(.denied, .granted) == .blocked(.speechDenied))
        #expect(access(.restricted, .granted) == .blocked(.restricted))
        #expect(access(.granted, .denied) == .blocked(.micDenied))
        #expect(access(.undetermined, .denied) == .blocked(.micDenied))
        #expect(access(.granted, .granted, onDevice: false) == .blocked(.unsupported))
        #expect(access(.granted, .granted, declared: false) == .blocked(.notDeclared))
    }

    @Test func onDeviceSupportIsOnlyAskedOnceAuthorized() {
        var asked = 0
        let probe: () -> Bool = { asked += 1; return true }
        _ = Dictation.access(speech: .undetermined, microphone: .undetermined, declared: true, onDevice: probe)
        _ = Dictation.access(speech: .denied, microphone: .granted, declared: true, onDevice: probe)
        _ = Dictation.access(speech: .granted, microphone: .granted, declared: false, onDevice: probe)
        #expect(asked == 0)
        _ = Dictation.access(speech: .granted, microphone: .granted, declared: true, onDevice: probe)
        #expect(asked == 1)
    }

    @Test func everyRefusalPointsAtTyping() {
        let refusals: [Dictation.Notice] = [.notDeclared, .speechDenied, .micDenied, .restricted, .unsupported, .notAuthorized,
                                            .micUnavailable, .recognitionFailed, .nothingHeard]
        for n in refusals { #expect(n.text.contains("打字"), "\(n)") }
        #expect(Dictation.Notice.timeLimit.text.contains("20"))
    }

    // MARK: - Permission never opens the microphone

    @Test func aBlockedPressSaysWhyAndStaysIdle() {
        var d = Dictation()
        #expect(d.handle(.press(.blocked(.micDenied))) == [.notice(.micDenied), .present])
        #expect(d.phase == .idle)
        #expect(d.handle(.press(.blocked(.unsupported))) == [.notice(.unsupported), .present])
        #expect(d.handle(.release).isEmpty)
    }

    @Test func aGrantNeverOpensTheMicrophone() {
        // Released before the answer: the usual case, the prompt takes the focus.
        var d = Dictation()
        let asked = d.handle(.press(.undetermined))
        #expect(asked == [.requestAccess(token: d.token)])
        #expect(d.phase == .authorizing)
        #expect(d.handle(.release).isEmpty)
        let late = d.handle(.authorized(token: d.token, .granted))
        #expect(late == [.notice(.pressAgain), .present])
        #expect(!opensMicrophone(late))
        #expect(d.phase == .idle)

        // Key still held when the answer arrives: still no microphone, press again.
        var held = Dictation()
        _ = held.handle(.press(.undetermined))
        let answer = held.handle(.authorized(token: held.token, .granted))
        #expect(!opensMicrophone(answer))
        #expect(held.phase == .idle)
        #expect(held.handle(.release).isEmpty)

        // Only the next press records.
        let next = held.handle(.press(.granted))
        #expect(next == [.startRecording(token: held.token)])
    }

    @Test func aRefusedPromptSaysWhy() {
        var d = Dictation()
        _ = d.handle(.press(.undetermined))
        #expect(d.handle(.authorized(token: d.token, .blocked(.speechDenied))) == [.notice(.speechDenied), .present])
        #expect(d.phase == .idle)
        _ = d.handle(.press(.undetermined))
        #expect(d.handle(.authorized(token: d.token, .undetermined)) == [.notice(.notAuthorized), .present])
        _ = d.handle(.press(.undetermined))
        #expect(d.handle(.authorized(token: d.token, .blocked(.unsupported))) == [.notice(.unsupported), .present])
    }

    @Test func staleOrRepeatedPermissionAnswersDoNothing() {
        var d = Dictation()
        _ = d.handle(.press(.undetermined))
        let first = d.token
        #expect(d.handle(.press(.undetermined)).isEmpty)  // a second press while the prompt is up
        _ = d.handle(.cancel)
        #expect(d.handle(.authorized(token: first, .granted)).isEmpty)  // cancelled meanwhile
        _ = d.handle(.press(.undetermined))
        #expect(d.handle(.authorized(token: first, .granted)).isEmpty)  // answer to an older press
        #expect(d.phase == .authorizing)
        _ = d.handle(.authorized(token: d.token, .granted))
        #expect(d.handle(.authorized(token: d.token, .granted)).isEmpty)  // delivered twice
    }

    // MARK: - Recording into the draft

    @Test func textOnlyGoesToTheDraft() {
        var d = recording()
        let t = d.token
        #expect(d.handle(.press(.granted)).isEmpty)  // key repeat
        #expect(d.handle(.heard(token: t, text: "查找", isFinal: false)) == [.draft("查找")])
        #expect(d.handle(.release) == [.stopRecording(token: t), .present])
        #expect(d.phase == .finishing)
        #expect(d.handle(.heard(token: t, text: "查找搜索。", isFinal: true)) == [.abort, .draft("查找搜索")])
        #expect(d.phase == .idle)
        #expect(d.text == "查找搜索")
        #expect(d.handle(.release).isEmpty)
    }

    @Test func recordingStopsAtTheTimeLimit() {
        var d = recording()
        let t = d.token
        _ = d.handle(.heard(token: t, text: "向下滚动", isFinal: false))
        #expect(d.handle(.limit(token: t)) == [.stopRecording(token: t), .notice(.timeLimit), .present])
        #expect(d.phase == .finishing)
        #expect(d.handle(.release).isEmpty)  // the key comes up later: nothing more to stop
        #expect(d.handle(.limit(token: t)).isEmpty)
        #expect(d.handle(.graceOver(token: t)) == [.abort])  // no final result in time: keep what was heard
        #expect(d.text == "向下滚动")
        #expect(d.phase == .idle)
    }

    @Test func theLimitOfAnEarlierPressDoesNotCutTheNextOne() {
        var d = recording()
        let first = d.token
        _ = d.handle(.release)
        _ = d.handle(.heard(token: first, text: "点击搜索", isFinal: true))
        let again = d.handle(.press(.granted))
        #expect(again == [.startRecording(token: d.token)])
        #expect(d.token != first)
        #expect(d.handle(.limit(token: first)).isEmpty)
        #expect(d.handle(.graceOver(token: first)).isEmpty)
        #expect(d.phase == .recording)
    }

    @Test func silenceIsReportedNotSent() {
        var d = recording()
        let t = d.token
        _ = d.handle(.release)
        #expect(d.handle(.graceOver(token: t)) == [.abort, .notice(.nothingHeard)])
        var e = recording()
        let u = e.token
        _ = e.handle(.release)
        #expect(e.handle(.heard(token: u, text: " ", isFinal: true)) == [.abort, .notice(.nothingHeard)])
        #expect(e.phase == .idle)
    }

    @Test func aRecogniserThatEndsOnItsOwnClosesTheMicrophoneAndShowsTheDraft() {
        var d = recording()
        let t = d.token
        #expect(d.handle(.heard(token: t, text: "输入你好", isFinal: true)) == [.abort, .draft("输入你好"), .present])
        #expect(d.phase == .idle)
        #expect(d.handle(.release).isEmpty)
    }

    @Test func failuresCloseTheMicrophone() {
        var d = recording()
        let t = d.token
        #expect(d.handle(.failed(token: t, .micUnavailable)) == [.abort, .notice(.micUnavailable), .present])
        #expect(d.phase == .idle)
        // With something already heard, the draft stays and no error is shown.
        var e = recording()
        let u = e.token
        _ = e.handle(.heard(token: u, text: "点击搜索", isFinal: false))
        _ = e.handle(.release)
        #expect(e.handle(.failed(token: u, .recognitionFailed)) == [.abort, .present])
        #expect(e.text == "点击搜索")
    }

    // MARK: - Cancel and stale callbacks

    @Test func cancelDropsEverythingStillOnItsWay() {
        var d = recording()
        let t = d.token
        #expect(d.handle(.cancel) == [.abort])
        #expect(d.phase == .idle)
        #expect(d.handle(.heard(token: t, text: "点击搜索", isFinal: false)).isEmpty)
        #expect(d.handle(.heard(token: t, text: "点击搜索", isFinal: true)).isEmpty)
        #expect(d.handle(.failed(token: t, .recognitionFailed)).isEmpty)
        #expect(d.handle(.limit(token: t)).isEmpty)
        #expect(d.handle(.graceOver(token: t)).isEmpty)
        #expect(d.handle(.cancel).isEmpty)
        // Cancelling while the prompt is up opens nothing either.
        var p = Dictation()
        _ = p.handle(.press(.undetermined))
        #expect(p.handle(.cancel).isEmpty)
        #expect(p.phase == .idle)
    }

    @Test func callbacksOfAnOlderRecognitionAreIgnored() {
        var d = recording()
        let first = d.token
        _ = d.handle(.release)
        // Pressed again before the first recognition finished: it is dropped, a new one starts.
        let again = d.handle(.press(.granted))
        #expect(again == [.abort, .startRecording(token: d.token)])
        #expect(d.handle(.heard(token: first, text: "旧的", isFinal: true)).isEmpty)
        #expect(d.handle(.failed(token: first, .recognitionFailed)).isEmpty)
        #expect(d.phase == .recording)
        #expect(d.handle(.heard(token: d.token, text: "新的", isFinal: false)) == [.draft("新的")])
        // Callbacks after the end change nothing.
        _ = d.handle(.release)
        _ = d.handle(.heard(token: d.token, text: "新的", isFinal: true))
        #expect(d.handle(.heard(token: d.token, text: "又来", isFinal: true)).isEmpty)
        #expect(d.text == "新的")
    }

    @Test func nothingEverAsksToSend() {
        // The effect vocabulary has no "send": the draft waits for Return or the 发送 button.
        var d = recording()
        let t = d.token
        var all = d.handle(.heard(token: t, text: "点击搜索", isFinal: false))
        all += d.handle(.release)
        all += d.handle(.heard(token: t, text: "点击搜索", isFinal: true))
        for e in all {
            switch e {
            case .draft, .present, .stopRecording, .abort, .notice: break
            case .requestAccess, .startRecording: Issue.record("unexpected \(e)")
            }
        }
    }

    // MARK: - Talk key

    @Test func talkKeyIsControlOptionSpace() {
        #expect(TalkKey.label == "⌃⌥Space")
        #expect(TalkKey.keyCode == 49)
        #expect(TalkKey.modifiers == 0x1800)
    }

    @Test func talkKeySkipsOccupiedBindingsAndHandlesRegistrationFailures() {
        let occupied = TalkKey.SystemShortcut(keyCode: 49, modifiers: 0x1800 | 0x10000, enabled: true)
        let second = TalkKey.SystemShortcut(keyCode: 49, modifiers: 0x1200, enabled: true)
        var attempts: [String] = []
        let chosen = TalkKey.choose(system: [occupied]) { attempts.append($0.label); return true }
        #expect(chosen == .alternate)
        #expect(attempts == ["⌃⇧Space"])
        #expect(TalkKey.choose(system: []) { $0 == .alternate } == .alternate)
        #expect(TalkKey.choose(system: []) { _ in false } == nil)
        #expect(TalkKey.choose(system: [occupied, second]) { _ in true } == nil)
        #expect(TalkKey.choose(system: [second]) { _ in true } == .preferred)
    }

    @Test func talkKeyConflictsAreReportedAndTheMicrophoneStays() {
        typealias S = TalkKey.SystemShortcut
        #expect(TalkKey.conflict(registered: true, system: []) == nil)
        let refused = TalkKey.conflict(registered: false, system: [])
        #expect(refused?.contains("麦克风") == true)
        // The system's own Control+Option+Space, when it is on.
        let clash = TalkKey.conflict(registered: true, system: [S(keyCode: 49, modifiers: 0x1800, enabled: true)])
        #expect(clash?.contains("麦克风") == true)
        #expect(TalkKey.conflict(registered: true, system: [S(keyCode: 49, modifiers: 0x1800, enabled: false)]) == nil)
        // Control+Space and Command+Space are other keys.
        #expect(TalkKey.conflict(registered: true, system: [S(keyCode: 49, modifiers: 0x1000, enabled: true),
                                                              S(keyCode: 49, modifiers: 0x0100, enabled: true)]) == nil)
        // Bits outside the four modifiers do not hide a clash.
        #expect(TalkKey.conflict(registered: true, system: [S(keyCode: 49, modifiers: 0x1800 | 0x10000, enabled: true)]) != nil)
    }
}
