import FreefallClient
import FreefallCore
import SwiftUI

/// Voice, one page per permission, then pick a model, a dry run, and the talk key.
/// 540 x 470, hidden title bar.
struct OnboardingView: View {
    static let windowID = NSUserInterfaceItemIdentifier("Freefall.onboarding")
    enum Page: Int, CaseIterable { case microphone, screen, accessibility, model, tryIt, sayHi }

    @ObservedObject var state: AppState
    @StateObject var perms = PermissionsModel()
    @ViewState var page: Page = .microphone
    @ViewState var replied = false
    @ViewState var keyDraft = ""
    @ViewState var keySaved = false
    @ViewState var replacing = false
    @ViewState var saveFailed = false
    var practiceOnly = false
    var finish: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            art.frame(height: page == .sayHi ? 145 : page == .model ? 160 : 200).clipped()
            VStack(alignment: .leading, spacing: 0) {
                if !practiceOnly { progress.padding(.bottom, 14) }
                content
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 32)
            .padding(.top, 18)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 540, height: 470)
        .background(P.surface)
        .ignoresSafeArea()
        .animation(Theme.Motion.soft, value: page)
        .onAppear { perms.refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if page == .microphone || page == .accessibility { perms.refresh() }
        }
        // macOS may ask the user to quit and reopen while changing Screen Recording.
        .onChange(of: page) { old, new in
            if !practiceOnly && (old == .screen || new == .screen) {
                state.defaults.set(new == .screen, forKey: "resumeScreenSetup")
            }
        }
        .onChange(of: state.provider) { _, provider in
            if practiceOnly && !LocalVision.isLocal(provider) { finish() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if let window = event.object as? NSWindow, window.identifier == Self.windowID, state.demo == .running {
                state.resetSession("已关闭预演。")
            }
        }
        .onChange(of: granted) { _, g in
            if g, isPermissionPage {
                let here = page
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if page == here && granted { next() } }
            }
        }
    }

    var granted: Bool {
        switch page {
        case .microphone: return perms.voice
        case .accessibility: return perms.accessibility
        case .screen, .model, .tryIt, .sayHi: return false
        }
    }

    var isPermissionPage: Bool { page.rawValue <= Page.accessibility.rawValue }

    func next() {
        if practiceOnly {
            if page == .screen { page = .tryIt } else { finish() }
            return
        }
        if let n = Page(rawValue: page.rawValue + 1) { page = n }
    }

    var progress: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(Page.allCases, id: \.self) { p in
                    Capsule()
                        .fill(p == page ? P.canopy : p.rawValue < page.rawValue ? P.canopy.opacity(0.5) : P.hairlineStrong)
                        .frame(width: 16, height: 3)
                }
            }
            Text("第 \(page.rawValue + 1) 步，共 \(Page.allCases.count) 步").font(T.caption).foregroundStyle(P.ink3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(page.rawValue + 1) 步，共 \(Page.allCases.count) 步")
    }

    struct Copy { let title, body, pane, waiting: String }
    var copy: Copy {
        switch page {
        case .microphone:
            return Copy(title: "用普通话说指令", body: "点麦克风说话，语音只在这台 Mac 上转成文字草稿。核对后再提交，也可以直接打字。",
                        pane: "", waiting: "需要麦克风和语音识别两项权限；只在你点“授权语音”或第一次按住说话时询问。")
        case .screen:
            return Copy(title: "允许查看屏幕", body: "预演和执行指令都需要录屏。本机识屏只在这台 Mac 上处理画面；使用云模型时，画面可能发送给所选服务。",
                        pane: "", waiting: "")
        case .accessibility:
            return Copy(title: "允许操作应用", body: "预演可以跳过。实际点击或输入需要辅助功能权限；后台模式不会因鼠标移动而停止。",
                        pane: "Privacy_Accessibility", waiting: "等待“辅助功能”权限")
        case .model:
            return Copy(title: "选择模型", body: "默认的“本机识屏”不需要 API Key。云模型的密钥存入登录钥匙串，只交给这台 Mac 上的 Freefall 服务。",
                        pane: "", waiting: "")
        case .tryIt:
            if LocalVision.isLocal(state.provider) {
                return Copy(title: "试试本机识屏", body: "点“开始预演”查找上方的文字。只识别练习窗口，不点击、不输入。", pane: "", waiting: "")
            }
            return Copy(title: "预演一次", body: "让主屏幕上只出现一个“搜索”按钮，再试“\(LocalVision.tryPhrase)”。预演会识别画面并标出目标，不点击。",
                        pane: "", waiting: "")
        case .sayHi:
            let action = state.talkKey == nil ? "点击菜单栏弹窗里的麦克风" : "按住下方快捷键"
            if LocalVision.isLocal(state.provider) {
                return Copy(title: "试试语音指令", body: "打开目标应用，\(action)说“向下滚动”。松开后核对草稿。要连续说话，请在菜单栏点“开始说话”。", pane: "", waiting: "")
            }
            return Copy(title: "试试语音指令", body: "\(action)说“\(LocalVision.tryPhrase)”，核对草稿后按回车提交。", pane: "", waiting: "")
        }
    }

    @ViewBuilder var content: some View {
        let c = copy
        Text(c.title).font(T.display).tracking(-0.4).foregroundStyle(P.ink).padding(.bottom, 8)
        Text(c.body).font(T.body).foregroundStyle(P.ink2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, page == .model ? 12 : 18)
        if page == .model {
            modelPicker
        } else if page == .tryIt {
            tryIt
        } else if page == .sayHi {
            if let binding = state.talkKey {
                HStack(spacing: 8) {
                    keycap("control", "⌃", lit: state.listening)
                    Text("+").font(T.body).foregroundStyle(P.ink3)
                    keycap(binding == .alternate ? "shift" : "option", binding == .alternate ? "⇧" : "⌥", lit: state.listening)
                    Text("+").font(T.body).foregroundStyle(P.ink3)
                    keycap(nil, "space", lit: state.listening, wide: true)
                }
                .padding(.bottom, 12)
            }
            if let note = state.hotkeyNote {
                Text(note).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true).padding(.bottom, 10)
            }
            HStack(spacing: 10) {
                Button("开始使用") {
                    state.onboarded = true
                    finish()
                }
                .buttonStyle(PrimaryButton())
            }
        } else if page == .microphone {
            // Voice is optional, and the system prompts only appear after this button or a press of the talk key.
            HStack(spacing: 10) {
                if granted {
                    Button("继续") { next() }.buttonStyle(PrimaryButton())
                } else {
                    Button("授权语音") { state.requestVoiceAccess() }.buttonStyle(PrimaryButton())
                    Button("以后再说") { next() }.buttonStyle(SecondaryButton())
                }
            }
            .padding(.bottom, 14)
            HStack(alignment: .top, spacing: 6) {
                if granted {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed).font(.system(size: 12))
                    Text("已授权").font(T.callout).foregroundStyle(P.ink2)
                } else {
                    Text(state.voiceNote ?? c.waiting).font(T.callout).foregroundStyle(P.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if page == .screen {
            ScreenPermissionView(access: state.screenAccess, next: next)
        } else {
            HStack(spacing: 10) {
                if granted {
                    Button("继续") { next() }.buttonStyle(PrimaryButton())
                } else {
                    if page == .accessibility {
                        Button("请求授权") { ControlAccess().requestAccessibility() }.buttonStyle(PrimaryButton())
                        Button("打开系统设置") { PermissionsModel.open(c.pane) }.buttonStyle(SecondaryButton())
                    } else {
                        Button("打开系统设置") { PermissionsModel.open(c.pane) }.buttonStyle(PrimaryButton())
                    }
                    Button("暂不") { next() }.buttonStyle(SecondaryButton())
                }
            }
            .padding(.bottom, 14)
            HStack(spacing: 6) {
                if granted {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed).font(.system(size: 12))
                    Text("已授权").font(T.callout).foregroundStyle(P.ink2)
                } else {
                    ProgressView().controlSize(.mini)
                    Text(c.waiting).font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
    }

    // MARK: - Pick a model

    /// 本机识屏 has no key, and asking about it never reaches the Keychain.
    var hasKey: Bool { state.keyAccount.map { KeychainStore.has(account: $0) } ?? true }

    @ViewBuilder var modelPicker: some View {
        let _ = keySaved  // re-read the Keychain after Save
        HStack(spacing: 8) {
            Picker("", selection: Binding(get: { state.provider }, set: { name in
                state.selectProvider(name)
                replacing = false
                saveFailed = false
                keyDraft = ""
            })) {
                ForEach(LocalVision.providerNames, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().frame(width: 130)
            .accessibilityLabel("模型来源")
            TextField("模型", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder)
                .disabled(LocalVision.isLocal(state.provider))
                .onSubmit { state.brainSettingsChanged() }
                .accessibilityLabel("模型")
        }
        .padding(.bottom, 8)
        if let account = state.keyAccount {
            HStack(spacing: 8) {
                if hasKey && !replacing {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed).font(.system(size: 12))
                    Text("\(account) 已存入钥匙串").font(T.callout).foregroundStyle(P.ink2)
                    Spacer()
                    Button("更换") { replacing = true }.buttonStyle(LinkButton())
                } else {
                    SecureField("粘贴 \(state.provider) 的密钥", text: $keyDraft).textFieldStyle(.roundedBorder)
                        .onSubmit(saveKey)
                    Button("保存", action: saveKey).buttonStyle(SecondaryButton()).disabled(keyDraft.isEmpty)
                }
            }
            .padding(.bottom, 6)
        }
        if saveFailed { Text("密钥保存失败，请重试。").foregroundStyle(.red) }
        Text(LocalVision.hint(provider: state.provider)).font(T.caption).foregroundStyle(P.ink3)
            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
        HStack(spacing: 10) {
            Button("继续") { next() }.buttonStyle(PrimaryButton())
            if !hasKey {
                Button("改用本机识屏") { state.selectProvider(LocalVision.providerName) }.buttonStyle(LinkButton())
                Button("改用演示模型") { state.selectProvider("Demo") }.buttonStyle(LinkButton())
            }
        }
    }

    func saveKey() {
        guard let account = state.keyAccount else { return }
        let k = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { return }
        saveFailed = !KeychainStore.save(k, account: account)
        guard !saveFailed else { return }
        replacing = false
        keyDraft = ""
        keySaved.toggle()
        state.brainSettingsChanged()
    }

    // MARK: - Dry run

    var practiceBusy: Bool {
        practiceOnly && (state.session != nil || state.status == .connecting || !LocalVision.isLocal(state.provider))
    }

    @ViewBuilder var tryIt: some View {
        HStack(spacing: 6) {
            switch state.demo {
            case .idle:
                Image(systemName: "eye").foregroundStyle(P.ink3).font(.system(size: 12))
                Text(LocalVision.isLocal(state.provider) ? "练习口令：\(LocalVision.tryPhrase)" : "模型：\(state.provider)（\(state.providerSpec)）")
                    .font(T.callout).foregroundStyle(P.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            case .running:
                ProgressView().controlSize(.mini)
                Text(state.brainNote ?? (state.status == .connected ? "正在识别目标文字" : "连接中"))
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            case .done(let n, let said):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed).font(.system(size: 12))
                Text(LocalVision.isLocal(state.provider) ? "已定位到上方的“搜索”，没有点击或输入。" :
                    (said.isEmpty ? "" : "\u{201C}\(said)\u{201D}\n") + "规划了 \(n) 步，没有点击或输入。")
                    .font(T.callout).foregroundStyle(P.ink2).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(P.cutaway).font(.system(size: 12))
                Text(why).font(T.callout).foregroundStyle(P.ink2).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(minHeight: 34, alignment: .topLeading)
        .padding(.bottom, 12)
        HStack(spacing: 10) {
            if case .done = state.demo {
                Button(practiceOnly ? "完成" : "继续") { next() }.buttonStyle(PrimaryButton())
                Button("再试一次") { state.runDemo() }.buttonStyle(SecondaryButton())
                    .disabled(practiceBusy)
            } else {
                Button(state.demo == .running ? "预演中…" : "开始预演") { state.runDemo() }.buttonStyle(PrimaryButton())
                    .disabled(state.demo == .running || practiceBusy)
                if state.status == .captureFailed {
                    Button("检查录屏权限") {
                        state.demo = .idle
                        state.resetSession()
                        page = .screen
                    }.buttonStyle(SecondaryButton())
                }
                Button(practiceOnly ? "关闭" : "跳过") {
                    if state.demo == .running { state.resetSession("已跳过预演。") }
                    next()
                }.buttonStyle(SecondaryButton())
            }
        }
    }

    func keycap(_ small: String?, _ main: String, lit: Bool, wide: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let small { Text(small).font(.system(size: 8)).foregroundStyle(P.ink3) }
            Text(main).font(.system(size: wide ? 13 : 15, weight: .medium)).foregroundStyle(P.ink)
        }
        .padding(.horizontal, 8)
        .frame(width: wide ? 96 : 50, height: 34, alignment: wide ? .leading : .center)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.keycap).fill(P.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.keycap).stroke(lit ? P.canopy : P.hairlineStrong, lineWidth: lit ? 1.5 : 1))
    }

    // MARK: - Art

    struct Chip { let name: String; let x: CGFloat; let y: CGFloat }
    static let chips = [Chip(name: "OpenRouter", x: -150, y: -24), Chip(name: "OpenAI", x: -55, y: 14),
                        Chip(name: "Anthropic", x: 55, y: -24), Chip(name: "Gemini", x: 150, y: 14),
                        Chip(name: LocalVision.providerName, x: 0, y: -56)]

    func providerChip(_ name: String, x: CGFloat, y: CGFloat) -> some View {
        let on = name == state.provider
        return Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.black.opacity(0.75))
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(on ? 1 : 0.7)))
            .overlay(Capsule().stroke(on ? P.canopy : Color.clear, lineWidth: 2))
            .offset(x: x, y: y)
    }

    @ViewBuilder var art: some View {
        ZStack {
            Theme.Gradient.altitude
            switch page {
            case .microphone:
                ZStack {
                    ForEach(0..<3) { i in
                        Circle().stroke(P.canopy.opacity(0.35 - Double(i) * 0.1), lineWidth: 2)
                            .frame(width: 70 + CGFloat(i) * 34, height: 70 + CGFloat(i) * 34)
                    }
                    BuddyView(state: .listening, micLevel: 0.5).scaleEffect(2.2)
                }
            case .screen:
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.85))
                        .frame(width: 180, height: 110)
                        .overlay(VStack(alignment: .leading, spacing: 7) {
                            ForEach(0..<4) { i in Capsule().fill(Color.black.opacity(0.12)).frame(width: CGFloat([120, 140, 90, 130][i]), height: 5) }
                        }.padding(.top, 14), alignment: .top)
                        .shadow(color: .black.opacity(0.15), radius: 10, y: 6)
                    CornerBrackets().stroke(P.canopy, lineWidth: 2).frame(width: 206, height: 136)
                    BuddyView(state: .idle).scaleEffect(1.6).offset(x: 94, y: 52)
                }
            case .accessibility:
                ZStack {
                    Text("搜索").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black.opacity(0.8))
                        .padding(.horizontal, 14).frame(height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white))
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
                    Circle().stroke(P.canopy, lineWidth: 2).frame(width: 40, height: 40).offset(x: 34, y: 14).opacity(0.6)
                    BuddyView(state: .working).scaleEffect(1.6).offset(x: 34 + 13 * 1.6 - 4, y: 14 + 13 * 1.6 - 4)
                }
            case .model:
                ZStack {
                    ForEach(Self.chips, id: \.name) { chip in providerChip(chip.name, x: chip.x, y: chip.y) }
                    BuddyView(state: .thinking).scaleEffect(1.8).offset(y: 50)
                }
            case .tryIt:
                if LocalVision.isLocal(state.provider) {
                    Text("搜索").font(.system(size: 48, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.86)).frame(width: 234, height: 115)
                        .background(RoundedRectangle(cornerRadius: 16).fill(.white))
                        .shadow(color: .black.opacity(0.13), radius: 13, y: 8)
                        .overlay {
                            if case .done = state.demo {
                                CornerBrackets().stroke(P.canopy, lineWidth: 2).padding(-10)
                            }
                        }
                } else {
                    previewArt
                }
            case .sayHi:
                ZStack {
                    ForEach(0..<2) { i in
                        Circle().stroke(P.canopy.opacity(0.3 - Double(i) * 0.12), lineWidth: 2)
                            .frame(width: 96 + CGFloat(i) * 40, height: 96 + CGFloat(i) * 40)
                    }
                    BuddyView(state: .listening, micLevel: 0.4).scaleEffect(1.8)
                    if replied {
                        Text("好的，文字先放进草稿。")
                            .font(T.bubble).foregroundStyle(P.ink)
                            .padding(.vertical, 9).padding(.horizontal, 12)
                            .floatingSurface(Capsule(), material: .regularMaterial)
                            .fixedSize()
                            .offset(x: 150, y: -6)
                    }
                }
            }
        }
        .environment(\.colorScheme, .light)
        .accessibilityHidden(true)
    }

    private var previewArt: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.85))
                .frame(width: 200, height: 120)
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)
            Circle().stroke(P.canopy, style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 40, height: 40)
                .offset(x: 40, y: 10)
            Text("预演").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(P.canopy)
                .offset(x: -54, y: -42)
            BuddyView(state: .working).scaleEffect(1.6).offset(x: 40 + 18, y: 10 + 18)
        }
    }
}

struct CornerBrackets: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let l: CGFloat = 16
        for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                            (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)]
        {
            p.move(to: CGPoint(x: c.x + l * dx, y: c.y))
            p.addLine(to: c)
            p.addLine(to: CGPoint(x: c.x, y: c.y + l * dy))
        }
        return p
    }
}
