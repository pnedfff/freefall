import FreefallClient
import SwiftUI

/// A user-triggered display check proves neither tab identity nor consent
/// to retry. It never captures a frame, resets a permission or submits.
struct TabAccessView: View {
    @ObservedObject var access: ScreenAccess
    @Binding var draft: String
    let command: String?
    let focus: () -> Void
    @ViewState private var checked = false

    private var verified: Bool { checked && access.status == .verified }

    private var message: String {
        if checked {
            switch access.status {
            case .checking: return "正在检查可共享的屏幕，不截取画面。"
            case .verified: return "已检测到可共享的屏幕。重新提交时会再核对目标窗口。"
            case .failed(let issue): return issue.message
            default: break
            }
        }
        return "无法核实浏览器窗口的共享状态。重新检测只查录屏权限和可用屏幕，不截取画面。"
    }

    private func recheck() {
        checked = true
        access.recheck()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message).font(T.body).foregroundStyle(P.ink2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if verified, let command, draft.isEmpty {
                    Button("取回口令") {
                        guard draft.isEmpty else { return }
                        draft = command
                        focus()
                    }
                    .buttonStyle(PrimaryButton()).help("只填入找标签的指令，不执行")
                }
                if verified {
                    Button("重新检测", action: recheck).buttonStyle(SecondaryButton())
                } else {
                    Button("重新检测", action: recheck).buttonStyle(PrimaryButton()).disabled(access.busy)
                    Button("打开录屏设置") { PermissionsModel.open("Privacy_ScreenCapture") }
                        .buttonStyle(LinkButton(color: P.canopyDeep))
                }
            }
        }
    }
}
