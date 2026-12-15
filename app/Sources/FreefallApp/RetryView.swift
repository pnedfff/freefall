import FreefallCore
import SwiftUI

extension HistoryRetry {
    var usesWeChat: Bool { action == .edit && WeChatForm(title) != nil }

    var label: String {
        if usesWeChat { return "微信取表" }
        switch action {
        case .preview: return "重试"
        case .edit: return "改后重试"
        case .review: return "确认重试"
        }
    }

    var symbol: String { usesWeChat ? "bubble.left.and.bubble.right" : action == .preview ? "arrow.clockwise" : "square.and.pencil" }

    /// The entire recent row and the button in History take the same path.
    func select(in state: AppState, editor: Binding<HistoryRetry?>) {
        guard !state.retryBusy else { return }
        if usesWeChat && state.canOpenForm {
            state.openCodexForm(title)
        } else if action == .preview {
            state.retry(self)
        } else {
            editor.wrappedValue = self
        }
    }
}

/// Editing a previous command never takes over the main composer.
struct RetryEditor: View {
    @ObservedObject var state: AppState
    let request: HistoryRetry
    @ViewState var text: String
    let close: () -> Void
    @FocusState private var focused: Bool

    var issue: String? { LocalVision.draftIssue(text, provider: request.provider) }
    var canSubmit: Bool {
        !state.retryBusy && request.previewText(edited: text, currentProvider: state.provider) != nil
    }

    func submit() {
        if canSubmit && state.retry(request, edited: text) { close() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.action == .edit ? "修改口令" : "核对重试内容").font(T.headline).foregroundStyle(P.ink)
            TextField("输入一条口令", text: $text, axis: .vertical)
                .lineLimit(2...5).font(T.body).textFieldStyle(.plain).focused($focused)
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(P.surfaceSunken))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? P.canopy : P.hairline))
                .accessibilityLabel("重试口令").onSubmit(submit)
            Text(hint).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if request.action == .edit && issue != nil {
                    Button(state.formIsOpen ? "返回填表窗口" : WeChatForm(text) != nil ? "微信取表" : "交给 Codex") {
                        state.openCodexForm(text)
                        close()
                    }.buttonStyle(PrimaryButton()).disabled(!state.canOpenForm)
                } else {
                    Button("预演重试", action: submit).buttonStyle(PrimaryButton()).disabled(!canSubmit)
                        .opacity(canSubmit ? 1 : 0.45)
                }
                Button("取消", action: close).buttonStyle(SecondaryButton()).keyboardShortcut(.cancelAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }

    var hint: String {
        if let issue {
            if request.action == .edit {
                return WeChatForm(text) != nil ? "在微信复制或拖入表格，核对后再确认分享。" : "可以从本机或微信选择表格，核对分享内容后才会交给 Codex。"
            }
            return issue
        }
        if state.retryBusy { return "请等当前操作结束后再重试。" }
        if request.action == .edit { return "将按当前画面重新预演，不点击、不输入。" }
        if LocalVision.scripted(provider: request.provider) { return "演示模型只会预演固定脚本。" }
        return "使用 \(state.provider) 预演时，口令和屏幕画面可能发送到所选服务。"
    }
}

/// A single large hit target, with an explicit action even without hover.
struct RecentRetryRow: View {
    let task: TaskRecord
    let request: HistoryRetry
    let age: String
    let busy: Bool
    let retrying: Bool
    let select: () -> Void
    @ViewState private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                StepGlyph(status: retrying ? .active : task.landed ? .done : .failed)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(T.body).foregroundStyle(P.ink).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(age).fixedSize()
                        Text("·")
                        Text(formatDuration(task.duration)).fixedSize()
                        if let note = task.displayNotes.last {
                            Text("·")
                            Text(note).lineLimit(1).foregroundStyle(P.ink2)
                        }
                    }
                    .font(T.caption).foregroundStyle(P.ink3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                badge
            }
            .padding(.vertical, 5).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(hovered && !busy ? P.ink.opacity(0.045) : Color.clear).padding(.horizontal, -5))
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { hovered = $0 }
        .help([task.title, task.displayNotes.last].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityLabel("\(request.label)：\(task.title)")
        .accessibilityHint(request.usesWeChat ? "打开取表窗口核对联系人，不立即操作微信" : request.action == .preview ? "按当前画面重新预演" : "打开独立编辑框，核对后预演")
    }

    private var badge: some View {
        let direct = request.action == .preview
        let tint = direct ? (scheme == .dark ? P.canopyHi : P.canopyDeep) : P.ink2
        let fill = direct ? P.canopySoft : P.surfaceSunken
        return HStack(spacing: 4) {
            if retrying {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: request.symbol).font(.system(size: 11, weight: .medium))
            }
            Text(retrying ? "重试中" : request.label).font(T.label)
        }
        .fixedSize().foregroundStyle(tint)
        .padding(.horizontal, 8).frame(height: 25)
        .background(RoundedRectangle(cornerRadius: 7).fill(fill))
        .opacity(busy && !retrying ? 0.5 : 1)
    }
}
