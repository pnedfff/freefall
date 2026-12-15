import FreefallClient
import SwiftUI

/// The same permission and recovery actions in onboarding and Settings → Privacy.
struct ScreenPermissionView: View {
    @ObservedObject var access: ScreenAccess
    var next: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: next == nil ? 6 : 14) {
            if let next {
                HStack(spacing: 10) {
                    if access.ready {
                        Button("继续", action: next).buttonStyle(PrimaryButton())
                        Button("重新检测", action: access.recheck).buttonStyle(SecondaryButton())
                    } else if access.status == .unknown || access.status == .requesting {
                        Button("请求录屏权限", action: access.request).buttonStyle(PrimaryButton())
                        Button("重新检测", action: access.recheck).buttonStyle(SecondaryButton())
                    } else {
                        Button("重新检测", action: access.recheck).buttonStyle(PrimaryButton())
                    }
                    if !access.ready {
                        Button("打开系统设置", action: openSettings).buttonStyle(SecondaryButton())
                        Button("暂不", action: next).buttonStyle(LinkButton())
                    }
                }
                .disabled(access.busy)
            } else {
                LabeledContent("屏幕录制") {
                    HStack {
                        if access.status == .unknown {
                            Button("请求授权", action: access.request)
                        }
                        Button("重新检测", action: access.recheck)
                        Button("打开", action: openSettings)
                    }
                    .disabled(access.busy)
                }
            }
            HStack(alignment: .top, spacing: 6) {
                if access.busy {
                    ProgressView().controlSize(.mini)
                } else if access.ready {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed)
                } else if case .failed = access.status {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(P.cutaway)
                }
                Text(message).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .font(T.callout)
        }
        .onAppear { access.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in access.refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in access.refresh() }
    }

    func openSettings() { PermissionsModel.open("Privacy_ScreenCapture") }

    var message: String {
        switch access.status {
        case .unknown: return "已经打开录屏开关？点“重新检测”。只查询可共享的屏幕，不截取画面。"
        case .requesting: return "请在系统弹窗中选择是否允许录屏。"
        case .needsSettings: return "请在系统弹窗中允许录屏。没有弹窗？打开系统设置，允许 Freefall 录制屏幕，再点“重新检测”。"
        case .checking: return "正在检查可共享的屏幕，不截取画面。"
        case .allowed: return "系统已允许 Freefall 录制屏幕。"
        case .verified: return "已检测到可共享的屏幕，可以预演。"
        case .failed(let issue): return issue.message
        }
    }
}
