import FreefallClient
import FreefallCore
import SwiftUI

/// Menu-bar popover: ask, pick a mode, watch the steps. Width 360.
struct PopoverView: View {
    @ObservedObject var state: AppState
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var openPractice: () -> Void = {}
    /// Nil means a deliberate microphone press. Text never opens the mic.
    var openTogether: (String?) -> Void = { _ in }
    @ViewState var request = ""
    @ViewState var single = false
    @ViewState private var exploring = true
    @ViewState private var guideTopic = TogetherGuide.tab
    /// Return or 发送. The app delegate hands the focus back first when the talk key opened the popover.
    var submit: ((String) -> Void)? = nil
    @FocusState var askFocused: Bool
    @ViewState var editingRetry: HistoryRetry?

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 10)
            if let note = state.brainNote, state.status == .connecting || failed {
                brainProblem(note).padding(.horizontal, 14).padding(.bottom, 10)
            }
            if let request = editingRetry {
                RetryEditor(state: state, request: request, text: request.title) { editingRetry = nil }
                    .id(request.id).padding(.horizontal, 14).padding(.bottom, 14)
            } else {
                composer
            }
        }
        .frame(width: 360)
        .background(P.surface.opacity(Theme.Accessibility.reduceTransparency ? 1 : 0))
        .onAppear(perform: focusDraft)
        .onChange(of: state.draftFocus) { _, _ in editingRetry = nil; single = true; focusDraft() }
        .onChange(of: state.provider) { _, _ in editingRetry = nil; single = false }
        .onChange(of: editingRetry?.id) { _, id in if id == nil { focusDraft() } }
    }

    var collaborative: Bool {
        LocalVision.isLocal(state.provider) && !single && !state.formIsOpen && !state.listening
            && state.current == nil && state.retrySourceID == nil && state.status != .connecting
    }

    @ViewBuilder var composer: some View {
        if state.together != nil {
            Button("回到一起做") { openTogether(nil) }.buttonStyle(PrimaryButton()).padding(.bottom, 14)
        } else if collaborative {
            togetherEntry.padding(.horizontal, 14).padding(.bottom, 14)
        } else {
            singleComposer
        }
        if let t = state.current {
            Divider().overlay(P.hairline)
            now(t).padding(14)
        }
        if collaborative && state.together == nil {
            Divider().overlay(P.hairline)
            starter.padding(.horizontal, 14).padding(.vertical, 11)
        }
        if !collaborative || !state.recent.isEmpty {
            Divider().overlay(P.hairline)
            recent.padding(14)
        }
        Divider().overlay(P.hairline)
        footer.padding(.horizontal, 14).padding(.vertical, 9)
    }

    @ViewBuilder var singleComposer: some View {
        askField.padding(.horizontal, 14)
        if state.formIsOpen {
            Text("填表窗口已打开。关闭后可继续识屏。").font(T.callout).foregroundStyle(P.ink2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 8)
        } else if let issue = draftIssue, !state.listening {
            Label(wechatForm ? "在微信复制表格，点「粘贴表格」即可填表。也可以直接拖入。" : formSuggested ? "先选表格、核对要分享的内容，确认后才会发送给 Codex。" : issue, systemImage: "info.circle")
                .font(T.callout).foregroundStyle(P.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.top, 8)
        } else {
            voiceHint.padding(.horizontal, 14).padding(.top, 7)
        }
        mode.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 12)
    }

    /// After the popover's window is key, so the draft can be edited and sent right away.
    func focusDraft() { DispatchQueue.main.async { askFocused = true } }

    var failed: Bool {
        if case .unreachable = state.status { return true }
        return state.status == .captureFailed
    }

    var statusText: (String, Color) {
        switch state.status {
        case .off: return ("待命", P.ink3)  // connects when something is asked
        case .connecting: return ("连接中", P.hold)
        case .unreachable: return ("连接失败", P.cutaway)
        case .captureFailed: return ("录屏失败", P.cutaway)
        case .connected:
            let s = state.label
            return s == .idle ? ("就绪", P.landed) : (s.word, s.dot)
        }
    }

    /// Why the brain is not there, in plain words, with a retry.
    func brainProblem(_ note: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if failed {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(P.cutaway)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if failed { Button("返回") { state.resetSession() }.buttonStyle(LinkButton()) }
        }
        .accessibilityElement(children: .combine)
    }

    var header: some View {
        HStack(spacing: 8) {
            DropMark(size: 16)
            Text("Freefall").font(T.headline).foregroundStyle(P.ink)
            if collaborative { Text("一起做").font(T.label).foregroundStyle(P.canopyDeep) }
            Spacer()
            HStack(spacing: 5) {
                Circle().fill(statusText.1).frame(width: 6, height: 6)
                Text(statusText.0).font(T.caption).foregroundStyle(P.ink2)
            }
            .accessibilityElement(children: .combine)
            Button(action: openSettings) {
                Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(P.ink2).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设置")
        }
    }

    var draftEmpty: Bool { state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var canSend: Bool {
        !state.formIsOpen && state.together == nil && !draftEmpty && draftIssue == nil && state.retrySourceID == nil
    }

    var instruction: String { request.trimmingCharacters(in: .whitespacesAndNewlines) }
    var asksForForm: Bool { WeChatForm(instruction) != nil || instruction.contains("填表") || instruction.contains("填写表格") }

    func startRequest() {
        guard !instruction.isEmpty, state.canStartTogether else { return }
        if asksForForm {
            state.openCodexForm(instruction)
        } else {
            openTogether(instruction)
        }
        request = ""
    }

    var togetherEntry: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                TextField("想让我帮你做什么？", text: $request, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.plain).font(T.body)
                    .foregroundStyle(P.ink).focused($askFocused)
                    .onSubmit(startRequest)
                    .accessibilityLabel("一起做指令")
                if instruction.isEmpty {
                    Button { openTogether(nil) } label: {
                        Label("开始说话", systemImage: "waveform")
                    }
                    .buttonStyle(PrimaryButton()).fixedSize()
                    .help("开始「一起做」并打开麦克风，普通话仅在这台 Mac 上识别")
                } else {
                    Button(asksForForm ? "取表" : TogetherGuide.isQuestion(instruction) ? "查看" : "开始", action: startRequest)
                        .buttonStyle(PrimaryButton()).fixedSize()
                }
            }
            .disabled(!state.canStartTogether)
            .padding(.leading, 12).padding(.trailing, 7).padding(.vertical, 7)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(askFocused ? P.canopy.opacity(0.6) : P.hairline))
            Text(asksForForm ? "先在本机核对表格，确认后才会分享。" : "切换和滚动直接执行。点击或输入前会先问你。")
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    var draftIssue: String? { LocalVision.draftIssue(state.draft, provider: state.provider) }

    var wechatForm: Bool { WeChatForm(state.draft) != nil }

    var formSuggested: Bool {
        draftIssue != nil && !state.listening && !state.formIsOpen &&
            (wechatForm || ["文件", "文档", "填", "表格", "报名", "登记"].contains(where: state.draft.contains))
    }

    /// The only way a request leaves the draft: Return in the field or the 发送 button.
    func send() {
        if formSuggested && state.canOpenForm { state.openCodexForm(state.draft); return }
        guard canSend else { return }
        if let submit { submit(state.draft) } else { state.ask(state.draft) }
    }

    var askField: some View {
        HStack(spacing: 8) {
            Button { state.listening ? state.stopListening() : state.startListening() } label: {
                ZStack {
                    Circle().fill(state.listening ? P.canopy : Color.clear)
                    Circle().stroke(state.listening ? Color.clear : P.canopy, lineWidth: 1.2)
                    Image(systemName: "mic.fill").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.listening ? .white : P.canopy)
                }
                .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.listening ? "停止收音" : "说话")
            TextField(LocalVision.isLocal(state.provider) ? "试试「查找 屏幕上的文字」" : "说一句或输入指令", text: $state.draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(T.body)
                .foregroundStyle(P.ink)
                .focused($askFocused)
                .onSubmit(send)
                .accessibilityLabel("指令草稿")
            if formSuggested {
                Button(wechatForm ? "微信取表" : "交给 Codex") { state.openCodexForm(state.draft) }
                    .buttonStyle(PrimaryButton()).fixedSize().disabled(!state.canOpenForm)
                    .opacity(state.canOpenForm ? 1 : 0.45)
            } else {
                Button(state.effectiveMode == .dryRun ? "预演" : "执行", action: send).buttonStyle(PrimaryButton())
                    .disabled(!canSend).opacity(canSend ? 1 : 0.45)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field).fill(P.surfaceSunken))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field).stroke(askFocused ? P.canopy.opacity(0.6) : P.hairline, lineWidth: askFocused ? 1.5 : 0.5))
    }

    /// Under the field: what voice input just said, a talk-key warning, or how to use it.
    var voiceHint: some View {
        HStack(alignment: .top, spacing: 6) {
            if let key = state.talkKey { Keycap(text: key.label, lit: state.listening).fixedSize() }
            Text(state.voiceNote ?? (state.listening ? "正在听，松开（或再点麦克风）结束，最长 \(Int(Dictation.maxSeconds)) 秒。"
                : state.hotkeyNote ?? "按住说话，松开修改，回车提交。"))
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// Live: always-on voice + screen session (README: Live mode). Cloud models only.
    var liveToggle: some View {
        HStack(spacing: 8) {
            Circle().fill(state.live ? P.canopy : P.ink3).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 1) {
                Text("实时模式").font(T.label).foregroundStyle(P.ink)
                Text(state.live ? (state.liveDetail ?? "正在听并看屏幕") : "持续收音并看屏幕，音频和画面发给云模型")
                    .font(T.caption).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { state.live }, set: { state.setLive($0) }))
                .toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityLabel("实时模式")
        }
    }

    /// Where the screen goes with the picked model.
    var modelNote: String {
        if LocalVision.isLocal(state.provider) { return "本机识屏 · 一次一条口令" }
        if state.provider == "Local" { return "Ollama · 请确认模型和服务地址。" }
        if LocalVision.scripted(provider: state.provider) { return "演示模型：按固定脚本走，始终是预演。" }
        return "云模型 \(state.provider)：执行时屏幕画面可能发送到该服务。"
    }

    var mode: some View {
        VStack(alignment: .leading, spacing: 7) {
            if LocalVision.allowsLive(provider: state.provider) { liveToggle.padding(.bottom, 3) }
            ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent)
            Text(LocalVision.scripted(provider: state.provider) ? InputMode.dryRun.note : state.mode.note)
                .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                .animation(Theme.Motion.snappy, value: state.mode)
            if !LocalVision.isLocal(state.provider) {
                Text(modelNote).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func now(_ t: TaskRecord) -> some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(text: "正在进行")
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.title).font(T.headline).foregroundStyle(P.ink).lineLimit(2)
                        Spacer()
                        Text(elapsed(t.duration)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink2)
                        Button { state.stop() } label: {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5).fill(P.cutaway).frame(width: 7, height: 7)
                                Text("停止").font(T.label).foregroundStyle(P.ink)
                            }
                            .padding(.horizontal, 7).frame(height: 22)
                            .background(Capsule().fill(P.surface))
                            .overlay(Capsule().stroke(P.hairlineStrong, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("停止任务")
                    }
                    .padding(.bottom, 8)
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(P.hairlineStrong).frame(width: 1).padding(.leading, 7.5).padding(.vertical, 8)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(t.steps) { s in
                                stepRow(s, time: ctx.date.timeIntervalSinceReferenceDate)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
                .animation(Theme.Motion.soft, value: t.steps)
            }
        }
    }

    func stepRow(_ s: Step, time: Double) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: s.status, time: time).background(Circle().fill(P.surfaceSunken))
            Text(s.text).font(s.status == .active || s.status == .waiting ? T.headline : T.body)
                .foregroundStyle(s.status == .todo ? P.ink3 : P.ink).lineLimit(1)
            Spacer()
            if s.status == .waiting {
                Text("\(state.countdown) 秒后").font(T.mono).foregroundStyle(P.hold)
            } else if s.totalMs > 0 {
                Text(String(format: "%.1f 秒", s.totalMs / 1000)).font(T.mono.monospacedDigit()).foregroundStyle(P.ink3)
            }
        }
        .frame(height: 24)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(s.status.rawValue)，\(String(format: "%.1f", s.totalMs / 1000)) 秒")
    }

    private var starter: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { exploring.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb").foregroundStyle(P.canopyDeep)
                    Text("试一试").font(T.headline).foregroundStyle(P.ink)
                    Spacer()
                    Text(exploring ? "填入后可修改" : "查看示例").font(T.callout).foregroundStyle(P.ink2)
                    Image(systemName: exploring ? "chevron.up" : "chevron.down")
                        .font(T.caption).foregroundStyle(P.ink2)
                }
                .frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(exploring ? "收起示例" : "展开示例")
            if exploring {
                TogetherGuideView(draft: $request, topic: $guideTopic) { focusDraft() }
            }
        }
    }

    var recent: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.recent.isEmpty && LocalVision.isLocal(state.provider) {
                SectionHeader(text: "试一句")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(LocalVision.examples, id: \.self) { phrase in
                        Button {
                            state.draft = phrase
                            askFocused = true
                        } label: {
                            HStack {
                                Text(phrase).font(T.body)
                                Spacer()
                                Image(systemName: "arrow.up.left").font(T.caption).foregroundStyle(P.ink3)
                            }
                            .padding(.horizontal, 10).frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 7).fill(P.surfaceSunken))
                        }
                        .buttonStyle(.plain)
                        .help("填入草稿，不执行")
                    }
                }
            } else {
                HStack {
                    SectionHeader(text: "最近")
                    if !state.recent.isEmpty {
                        Text(state.retryBusy ? "当前操作结束后可重试" : "单步重试仅预演")
                            .font(T.caption).foregroundStyle(P.ink3).fixedSize()
                    }
                }
                if state.recent.isEmpty { Text("还没有任务").font(T.callout).foregroundStyle(P.ink2) }
            }
            ForEach(state.recent) { task in
                if let request = task.retry(for: state.provider) {
                    RecentRetryRow(task: task, request: request, age: ago(task.started),
                                   busy: state.retryBusy, retrying: state.retrySourceID == task.id) {
                        request.select(in: state, editor: $editingRetry)
                    }
                }
            }
        }
    }

    var footer: some View {
        HStack(spacing: 10) {
            Button("历史", action: openHistory).buttonStyle(LinkButton())
            if LocalVision.isLocal(state.provider) {
                if state.onboarded {
                    Button("识屏练习", action: openPractice).buttonStyle(LinkButton())
                        .disabled(state.formIsOpen || state.session != nil || state.status == .connecting)
                }
                Button(single ? "一起做" : "单步工具") { single.toggle(); focusDraft() }
                    .buttonStyle(LinkButton()).disabled(state.retryBusy || state.session != nil)
                    .help(single ? "回到连续会话入口" : "使用原来的单步预演、后台和前台口令")
            }
            Spacer(minLength: 0)
            if !state.formIsOpen {
                Button("粘贴表格", action: state.pasteCodexTable)
                    .buttonStyle(LinkButton(color: P.canopyDeep)).fixedSize().disabled(!state.canOpenForm)
                    .help("复制一份 Excel 或 Word 文件后，点这里查看待填字段。不会读取剪贴板文字。")
            }
            if collaborative || !formSuggested {
                Button(state.formIsOpen ? "返回填表" : "交给 Codex") { state.openCodexForm(collaborative ? request : state.draft) }
                    .buttonStyle(LinkButton()).fixedSize().disabled(!state.canOpenForm)
                    .help("选择表格和资料，确认后再发送给 Codex")
            }
            Button("退出") { NSApp.terminate(nil) }.buttonStyle(LinkButton())
        }
    }

    func elapsed(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }

    func ago(_ d: Date) -> String {
        let s = Date().timeIntervalSince(d)
        if s < 60 { return "刚刚" }
        if s < 3600 { return "\(Int(s / 60)) 分钟前" }
        if s < 86400 { return "\(Int(s / 3600)) 小时前" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEE"
        return f.string(from: d)
    }
}
