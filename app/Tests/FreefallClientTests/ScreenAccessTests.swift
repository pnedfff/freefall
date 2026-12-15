import Foundation
import ScreenCaptureKit
import Testing
@testable import FreefallClient

/// No system dialogs, streams, microphones or input events.
@MainActor @Suite struct ScreenAccessTests {
    func settled(_ access: ScreenAccess) async throws {
        for _ in 0..<200 where access.busy { try await Task.sleep(nanoseconds: 5_000_000) }
        try #require(!access.busy)
    }

    @Test func passiveChecksDoNotPromptAndFollowSystemChanges() {
        var allowed = false
        let access = ScreenAccess(preflight: { allowed }, ask: { Issue.record("unexpected prompt"); return false },
                                  displaysAvailable: { Issue.record("unexpected display check"); return false })
        access.refresh()
        #expect(access.status == .unknown)
        allowed = true
        access.refresh()
        #expect(access.ready && access.status == .allowed)
        allowed = false
        access.refresh()
        #expect(!access.ready && !access.busy)
    }

    @Test func explicitRequestDoesNotStartASecondPrompt() async throws {
        var allowed = false
        let access = ScreenAccess(preflight: { allowed }, ask: { false },
                                  displaysAvailable: { Issue.record("unexpected probe"); return false })
        access.request()
        #expect(access.status == .requesting)
        access.recheck()
        try await settled(access)
        #expect(access.status == .needsSettings)
        allowed = true
        access.refresh()
        #expect(access.ready)
    }

    @Test func grantWorksEvenIfPreflightHasNotCaughtUp() async throws {
        let access = ScreenAccess(preflight: { false }, ask: { true }, displaysAvailable: { true })
        access.request()
        try await settled(access)
        access.refresh()
        #expect(access.status == .allowed)
        access.recheck()
        try await settled(access)
        access.refresh()
        #expect(access.status == .verified)
    }

    @Test func stalePreflightDoesNotHideRealFailure() async throws {
        let access = ScreenAccess(preflight: { true }, ask: { true }, displaysAvailable: {
            throw NSError(domain: SCStreamError.errorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        })
        access.refresh()
        #expect(access.ready)
        access.recheck()
        try await settled(access)
        access.refresh()
        #expect(access.status == .failed(.permission))
        #expect(!access.ready)
    }

    @Test func displayAndSystemFailuresAreNotPermissionErrors() async throws {
        let access = ScreenAccess(preflight: { false }, ask: { false }, displaysAvailable: { false })
        access.recheck()
        try await settled(access)
        #expect(access.status == .failed(.noDisplay))
        #expect(ScreenIssue(ScreenCapturer.noDisplayError) == .noDisplay)
        #expect(ScreenIssue(NSError(domain: SCStreamError.errorDomain, code: -3814)) == .noDisplay)
        #expect(ScreenIssue(NSError(domain: "other", code: -3801)) == .system(-3801))
        #expect(ScreenIssue(NSError(domain: SCStreamError.errorDomain, code: -3802)) == .system(-3802))
    }

    @Test func timeoutCanRetryAndLateResultCannotUndoRetry() async throws {
        let access = ScreenAccess(preflight: { false }, ask: {
            try? await Task.sleep(nanoseconds: 120_000_000)
            return false
        }, displaysAvailable: { true }, timeout: 0.04)
        access.request()
        try await settled(access)
        #expect(access.status == .failed(.timeout))
        access.recheck()
        try await settled(access)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(access.status == .verified)
    }

    @Test func captureFailureWinsOverOlderProbe() async throws {
        let access = ScreenAccess(preflight: { true }, ask: { true }, displaysAvailable: { true })
        access.recheck()
        access.report(.permission)
        try await Task.sleep(nanoseconds: 30_000_000)
        access.refresh()
        #expect(access.status == .failed(.permission))
    }

    @Test func sessionReportsOnlyTheCurrentCapturersFailure() {
        let session = ClientSession(config: SessionConfig())
        let first = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        let current = ScreenCapturer(options: CaptureOptions(), clock: session.clock) { _ in }
        session.capturer = current
        session.capturing = true
        var issues: [ScreenIssue] = []
        session.events.captureFailed = { issues.append($0) }
        let denied = NSError(domain: SCStreamError.errorDomain, code: -3801)
        session.captureDidFail(first, error: denied)
        #expect(session.capturing && issues.isEmpty)
        session.captureDidFail(current, error: denied)
        #expect(!session.capturing && issues == [.permission])
        session.close()
        session.captureDidFail(current, error: denied)
        #expect(issues == [.permission])
    }
}

@Suite struct PracticeWindowTests {
    @Test func onlyTheRequestedVisibleWindowInThisProcessIsAccepted() {
        let mine = ProcessInfo.processInfo.processIdentifier
        #expect(ScreenCapturer.isPracticeWindow(id: 71, pid: mine, onScreen: true, layer: 0, requested: 71))
        #expect(!ScreenCapturer.isPracticeWindow(id: 1, pid: mine, onScreen: true, layer: 0, requested: 71))
        #expect(!ScreenCapturer.isPracticeWindow(id: 0, pid: mine, onScreen: true, layer: 0, requested: 0))
        #expect(!ScreenCapturer.isPracticeWindow(id: 71, pid: nil, onScreen: true, layer: 0, requested: 71))
        #expect(!ScreenCapturer.isPracticeWindow(id: 71, pid: mine + 1, onScreen: true, layer: 0, requested: 71))
        #expect(!ScreenCapturer.isPracticeWindow(id: 71, pid: mine, onScreen: false, layer: 0, requested: 71))
        #expect(!ScreenCapturer.isPracticeWindow(id: 71, pid: mine, onScreen: true, layer: 3, requested: 71))
        #expect(CaptureOptions().practiceWindowID == nil)
        #expect(ScreenIssue(ScreenIssue.practiceUnavailable) == .practiceUnavailable)
    }
}
