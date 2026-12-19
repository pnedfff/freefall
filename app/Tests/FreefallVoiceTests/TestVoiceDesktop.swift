import Foundation
import FreefallClient
import FreefallCore
#if SWIFT_PACKAGE
@testable import FreefallVoice
#endif

/// Test-only port. Never inspects the real desktop or controls a system player.
@MainActor final class TestVoiceDesktop: VoiceWorkspace {
    var current: TogetherApp? = TogetherApp(pid: 11, name: "星河便签", bundleID: "test.notes")
    let spokenNames = ["星河便签","晨光日程","云帆看板"]
    var actions = [String]()
    var applied = [String]()
    var page = "展览在 6 月 8 日开幕，首日只接待预约观众。每场 24 人，不售现场票。"
    var selection = "请在 4 月 12 日前寄出 36 件样品，收件地址不变。"
    var title = "测试页"
    var serial = 0
    var blocked = false

    func reset() {}

    func execute(_ step: VoiceStep, material: String, target: TogetherApp?, ticket: TurnPermit) async throws -> WorkspaceResult {
        try ticket.check()
        guard target == current else { throw MindFailure.interrupted }
        actions.append(step.key)
        switch step.op {
        case .open:
            let pid: Int32 = step.arg == "星河便签" ? 11 : step.arg == "晨光日程" ? 22 : 33
            current = TogetherApp(pid: pid, name: step.arg, bundleID: "test.\(pid)")
            return .done("已切到" + step.arg)
        case .page: return .material(page)
        case .sel, .copy: return .material(selection)
        case .click, .dir, .put:
            guard let app = current else { throw MindFailure.interrupted }
            serial += 1
            let field = TogetherTarget(label: step.arg, kind: step.op == .click ? "按钮" : "文本框", frame: .zero,
                                       pid: app.pid, handle: serial)
            let review = VoiceReview(step: step, app: app, location: location(app), element: field,
                                     text: step.op == .put ? material : step.arg, title: step.op == .click ? "在\(app.name)点击？" : "写入\(app.name)？")
            return .review(review)
        default: return .done(step.title)
        }
    }

    func location(_ app: TogetherApp) -> TogetherLocation? {
        TogetherLocation(window: UInt32(app.pid), title: title)
    }

    func apply(_ review: VoiceReview, ticket: TurnPermit) async throws -> String {
        try ticket.check()
        guard !blocked, let app = current, review.app == app, review.location == location(app) else { throw MindFailure.interrupted }
        applied.append(app.name + ":" + review.text)
        return review.step.op == .click ? "已点击「\(review.text)」" : "已写入" + app.name
    }

    func restore(_ review: VoiceReview, ticket: TurnPermit) async throws {
        try ticket.check()
        guard !blocked, let app = review.app, review.location == location(app) else { throw MindFailure.interrupted }
        actions.append("restore " + app.name)
        current = app
    }
}
