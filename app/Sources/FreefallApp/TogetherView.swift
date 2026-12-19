import AppKit
import FreefallClient
import FreefallCore
import struct FreefallKit.ReturnQueue
import SwiftUI

/// A nonactivating, content-sized strip. Keep its top edge in place when
/// a confirmation appears; the text field is the only control needing focus.
final class TogetherPanel: NSPanel {
    init(controller: TogetherController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: TogetherView.width, height: 136),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Freefall · 一起做"
        controllerPause = { [weak controller] in controller?.runner.send(.pause) }
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: TogetherView(controller: controller, resize: { [weak self] height in
            self?.fit(height)
        }))
        host.sizingOptions = []
        contentView = host
        fit(host.fittingSize.height)
        if let area = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.maxX - frame.width - 22, y: area.maxY - frame.height - 20))
        }
    }

    private func fit(_ height: CGFloat) {
        guard height.isFinite, height > 0, abs(frame.height - ceil(height)) > 0.5 else { return }
        var rect = frame
        rect.origin.y = frame.maxY - ceil(height)
        rect.size.height = ceil(height)
        if let area = screen?.visibleFrame { rect.origin.y = max(rect.minY, area.minY) }
        setFrame(rect, display: true)
        invalidateShadow()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { controllerPause() }
    var controllerPause: () -> Void = {}
}

struct TogetherView: View {
    static let width: CGFloat = 346
    @ObservedObject var controller: TogetherController
    var resize: (CGFloat) -> Void = { _ in }
    @FocusState var typing: Bool
    @ViewState var expanded = false
    @ViewState private var exploring = false
    @ViewState private var guideTopic = TogetherGuide.tab

    private var session: TogetherSession { controller.session }
    private var paused: Bool { session.phase == .paused }
    private var hasWork: Bool { session.phase != .idle && session.phase != .ended }
    private var draftEmpty: Bool { controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let request = session.confirm {
                confirmation(request)
            } else {
                activity
                if exploring {
                    TogetherGuideView(draft: $controller.draft, topic: $guideTopic, fieldBelow: true) {
                        typing = true
                    }
                } else if controller.accessIssue == nil && draftEmpty {
                    followUp
                }
            }
            if !session.suspendedTasks.isEmpty {
                ReturnQueue(session, compact: true, discard: controller.discardSuspended)
            }
            if expanded && !session.items.isEmpty { timeline }
            input
        }
        .onChange(of: session.hint, initial: true) { _, hint in exploring = hint == .explore }
        .onChange(of: exploring) { _, visible in
            if visible { guideTopic = .suggested(for: session.context ?? session.front) }
        }
        .onChange(of: session.phase) { _, phase in
            if phase == .working || phase == .confirming { exploring = false }
        }
        .padding(12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(P.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.popover))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.popover).stroke(P.hairlineStrong, lineWidth: 1))
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.height, initial: true) { _, height in
                DispatchQueue.main.async { resize(height) }
            }
        })
    }

    private var phaseText: String {
        switch session.phase {
        case .working: return "正在做"
        case .confirming: return "请确认"
        case .paused: return "已暂停"
        case .ended: return "已结束"
        case .idle: return session.listening ? "在听" : "一起做"
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if session.listening {
                Image(systemName: "waveform").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(P.canopy).symbolEffect(.variableColor.iterative, isActive: !Theme.Motion.reduce)
                    .accessibilityLabel("正在收音")
            } else {
                DropMark(size: 15)
            }
            Text(phaseText).font(T.headline).foregroundStyle(P.ink).fixedSize()
            if let name = session.context?.name ?? session.front?.name {
                Text(name).font(T.callout).foregroundStyle(P.ink2).lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 1)
            if !hasWork || exploring {
                Button { exploring.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: exploring ? "chevron.up" : "lightbulb")
                        Text(exploring ? "收起" : "试一试")
                    }
                    .font(T.label).frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(P.canopyDeep).fixedSize()
                .accessibilityLabel(exploring ? "收起示例" : "试一试，查看指令示例")
            }
            if !session.items.isEmpty {
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "list.bullet")
                        .font(T.label).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(P.ink2)
                .help("查看本次步骤").accessibilityLabel(expanded ? "收起步骤" : "查看本次步骤")
            }
            if hasWork {
                Button(action: controller.pauseOrResume) {
                    Label(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill")
                        .font(T.label).padding(.horizontal, 8).frame(height: 24)
                        .background(P.surfaceSunken, in: Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(P.ink).fixedSize()
            }
            Button(action: controller.shutdown) {
                Label("结束", systemImage: "stop.fill").font(T.label)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(P.cutaway.opacity(0.09), in: Capsule())
            }
            .buttonStyle(.plain).foregroundStyle(P.cutaway).fixedSize()
            .help("结束协作并关闭麦克风（连按两次 Esc）")
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !session.hearing.isEmpty && !paused {
                Text(session.hearing).font(T.title).foregroundStyle(P.ink).lineLimit(2)
                    .truncationMode(.head)
            }
            if session.hint == .checkScreen {
                TabAccessView(access: controller.screenAccess, draft: $controller.draft,
                              command: session.tabRetry) { typing = true }
                    .id(session.items.last?.id)
            } else if let app = session.returningJob?.app {
                Label("正在接回「" + app.name + "」的任务", systemImage: "arrow.uturn.backward")
                    .font(T.body).foregroundStyle(P.ink2)
            } else if !session.status.isEmpty {
                Text(session.status).font(T.body).foregroundStyle(P.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let issue = controller.accessIssue {
                HStack(spacing: 10) {
                    if issue == .accessibility && !controller.requestedAccessibility {
                        Button("请求授权", action: controller.requestAccess).buttonStyle(PrimaryButton())
                        Button("打开系统设置", action: controller.openSettings).buttonStyle(SecondaryButton())
                    } else {
                        Button("打开系统设置", action: controller.openSettings).buttonStyle(PrimaryButton())
                    }
                    Button("重新检测") { controller.recheckAccess(manual: true) }.buttonStyle(LinkButton(color: P.canopyDeep))
                }
                .padding(.top, 5)
                .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                    controller.recheckAccess()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var followUp: some View {
        switch session.hint {
        case .next(let text):
            fillButton("接着试", title: text, draft: text)
        case .edit(let text):
            fillButton("再试一次", title: "修改标签名", draft: text)
        default:
            EmptyView()
        }
    }

    private func fillButton(_ label: String, title: String, draft: String) -> some View {
        HStack(spacing: 8) {
            Text(label).font(T.callout).foregroundStyle(P.ink2)
            Button {
                guard draftEmpty else { return }
                controller.draft = draft
                typing = true
            } label: {
                HStack(spacing: 5) {
                    Text(title).font(T.label)
                    Image(systemName: "arrow.down.left").font(T.caption)
                }
                .foregroundStyle(P.canopyDeep)
                .frame(height: 24).padding(.horizontal, 9).background(P.canopySoft, in: Capsule())
            }
            .buttonStyle(.plain).help("只填入草稿，不执行")
        }
    }

    private var timeline: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(session.items.suffix(5))) { item in
                HStack(spacing: 8) {
                    StepGlyph(status: Self.glyph(item.state))
                    Text(item.step.words).font(T.callout)
                        .foregroundStyle(item.state == .dropped ? P.ink3 : P.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if item.state == .failed { Text("未完成").font(T.caption).foregroundStyle(P.cutaway) }
                }
                .help(item.note)
            }
        }
        .padding(8)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.field))
    }

    private static func glyph(_ state: TogetherSession.Item.State) -> Step.Status {
        switch state {
        case .done: return .done
        case .failed: return .failed
        case .probing, .ready, .running: return .active
        case .confirming, .held: return .waiting
        case .queued, .dropped: return .todo
        }
    }

    private func confirmation(_ request: TogetherSession.Confirm) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if request.summary.count > 72 || request.summary.contains("\n") {
                ScrollView {
                    Text(request.summary).font(T.headline).foregroundStyle(P.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                .frame(height: 114)
            } else {
                Text(request.summary).font(T.headline).foregroundStyle(P.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 7) {
                Text(session.listening ? "说“确认”或“取消”" : "只执行这一步").font(T.callout).foregroundStyle(P.ink2)
                Spacer(minLength: 0)
                Button("取消") { controller.answer(request, false) }.buttonStyle(SecondaryButton())
                Button("确认") { controller.answer(request, true) }.buttonStyle(PrimaryButton())
            }
        }
        .padding(10)
        .background(P.canopySoft, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    private var inputPrompt: String {
        if session.awaitingCorrection { return "直接说或输入新的目标" }
        if session.canInterpose {
            return session.listening ? "说「插队」加临时任务" : "输入临时任务后点「插队」"
        }
        return session.listening ? "接着说，或打字改口" : "打字，或点麦克风说话"
    }

    private var input: some View {
        HStack(spacing: 9) {
            Button(action: controller.toggleMicrophone) {
                Image(systemName: session.listening ? "mic.fill" : "mic")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(session.listening ? Color.white : P.canopyDeep)
                    .frame(width: 30, height: 30)
                    .background(session.listening ? P.canopy : P.surface, in: Circle())
            }
            .buttonStyle(.plain)
            .help(session.listening ? "关闭麦克风" : "开始连续说话，仅在本机识别")
            .accessibilityLabel(session.listening ? "关闭麦克风" : "开始说话")
            TextField(inputPrompt, text: Binding(get: { controller.draft }, set: controller.edit))
                .textFieldStyle(.plain).font(T.body).foregroundStyle(P.ink)
                .focused($typing).onSubmit(submit).accessibilityLabel("补充或修改指令")
            if !draftEmpty {
                if session.canInterpose && !TogetherGuide.isQuestion(controller.draft) {
                    Button {
                        controller.interpose()
                        typing = !controller.draft.isEmpty
                    } label: {
                        Label("插队", systemImage: "arrow.turn.up.left")
                            .font(T.label).fixedSize().foregroundStyle(P.canopyDeep)
                            .padding(.horizontal, 9).frame(height: 28)
                            .background(P.canopySoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("先做输入框里这件事，做完再回来。⌘↩")
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("先做这件，完成后继续原任务")
                }
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)).foregroundStyle(P.canopy)
                }
                .buttonStyle(.plain).accessibilityLabel(TogetherGuide.isQuestion(controller.draft) ? "查看示例" : "执行指令")
                .help(session.canInterpose ? "提交普通指令会替换当前任务。想回来请点「插队」。" : "提交指令")
            }
        }
        .padding(5)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(typing ? P.canopy.opacity(0.65) : .clear, lineWidth: 1))
    }

    private func submit() {
        guard !draftEmpty else { return }
        typing = false
        exploring = TogetherGuide.isQuestion(controller.draft)
        controller.submit()
    }
}
