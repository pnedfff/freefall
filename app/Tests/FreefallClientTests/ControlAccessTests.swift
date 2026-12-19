import Testing
@testable import FreefallClient

@Suite struct ControlAccessTests {
    @Test func recoveryDoesNotArmOrRetry() {
        var allowed = false, taps = 0, prompts = 0
        let check = ControlAccess(trusted: { allowed }, canListen: { true }, prompt: { prompts += 1 })
        let need = check.missingForStart { taps += 1; return true }
        #expect(need == .accessibility && taps == 0 && prompts == 0)
        check.requestAccessibility()
        #expect(check.recheck(.accessibility) == .accessibility && prompts == 1)
        allowed = true
        #expect(check.recheck(.accessibility) == nil && taps == 0)
        check.requestAccessibility()
        #expect(prompts == 1)
        #expect(check.missingForStart { taps += 1; return true } == nil)
        #expect(taps == 1)
        allowed = false
        #expect(check.missingForStart { taps += 1; return true } == .accessibility)
        #expect(taps == 1)
    }

    @Test func monitorFailureDoesNotSendTheUserBackToAccessibility() {
        var allowed = true, listening = false
        let check = ControlAccess(trusted: { allowed }, canListen: { listening }, prompt: { Issue.record("prompted during check") })
        #expect(check.missingForStart { false } == .inputMonitoring)
        #expect(check.recheck(.inputMonitoring) == .inputMonitoring)
        listening = true
        #expect(check.recheck(.inputMonitoring) == nil)
        #expect(check.missingForStart { false } == .inputMonitoring)
        allowed = false
        #expect(check.recheck(.inputMonitoring) == .accessibility)
    }
}
