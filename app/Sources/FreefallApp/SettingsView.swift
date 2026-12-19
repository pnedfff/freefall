import FreefallClient
import FreefallCore
import Speech
import SwiftUI

/// Settings: 700 x 520, sidebar + grouped forms.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "通用", voice = "语音", models = "模型", safety = "安全", shortcuts = "快捷键", privacy = "隐私", about = "关于"
        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .general: return ("gearshape.fill", .gray)
            case .voice: return ("mic.fill", P.canopy)
            case .models: return ("cpu", P.sky)
            case .safety: return ("shield.fill", P.hold)
            case .shortcuts: return ("command", .gray)
            case .privacy: return ("lock.fill", P.landed)
            case .about: return ("info", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    @StateObject private var permissions = PermissionsModel()
    @ViewState var pane: Pane? = .general

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(p.rawValue).font(T.body).foregroundStyle(pane == p ? Color.white : P.ink)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: general
                case .models: models
                case .safety: safety
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .voice: voice
                case .about: about
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text((pane ?? .general).rawValue).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 700, height: 520)
    }

    /// Wrapping secondary text under a control.
    func note(_ text: String) -> some View {
        Text(text).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
    }

    var general: some View {
        Form {
            Section(header: FormHeader("行为")) {
                LabeledContent("模式") {
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 250)
                }
                note(state.mode.note + "每次启动都从预演开始。")
                Toggle("显示屏幕上的小助手", isOn: $state.showBuddy)
                Toggle("空闲时跟随鼠标指针", isOn: $state.followCursor)
            }
            safetySection
            brainSection
        }
    }

    var safetySection: some View {
        Section(header: FormHeader("安全")) {
            note("本机识屏在实际点击和输入前会再次确认。超时自动取消。支付、删除、发送等重要操作请手动完成。")
            Toggle(isOn: $state.driveConsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许前台模式")
                    note("前台模式使用你的真实鼠标和键盘。连按两次 Esc 停止。")
                }
            }
            LabeledContent("停止") { Text("连按两次 Esc（需输入监控权限）").foregroundStyle(P.ink2) }
        }
    }

    /// What the picked model needs and where the screen goes.
    var modelNote: String {
        let hint = LocalVision.hint(provider: state.provider)
        if LocalVision.isLocal(state.provider) {
            return "\(hint)能做的事：\(LocalVision.examples.joined(separator: "、"))，每次一个动作。"
        }
        if LocalVision.scripted(provider: state.provider) { return hint }
        return "云模型：执行时屏幕画面可能发送到 \(state.provider)。\(hint)"
    }

    var brainSection: some View {
        Section(header: FormHeader("模型与服务")) {
            LabeledContent("模型") {
                HStack {
                    Picker("", selection: Binding(get: { state.provider }, set: { state.selectProvider($0) })) {
                        ForEach(LocalVision.providerNames, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(width: 110)
                    TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 130)
                        .disabled(LocalVision.isLocal(state.provider))
                        .onSubmit { state.brainSettingsChanged() }
                }
            }
            note(modelNote)
            if LocalVision.isLocal(state.provider), let port = state.brain.visionURL?.port {
                LabeledContent("本机识屏") { Text("正在使用端口 \(port)").foregroundStyle(P.ink2) }
            }
            LabeledContent(LocalVision.isLocal(state.provider) ? "首选地址" : "服务地址") {
                HStack(spacing: 8) {
                    statusDot
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                    if case .unreachable = state.status { Button("重置连接") { state.resetSession() } }
                }
            }
            if LocalVision.isLocal(state.provider) {
                note("首选端口被占用时自动使用空闲端口，不会连接占用它的程序。")
            }
            if let why = state.brainNote { note(why).textSelection(.enabled) }
            if !LocalVision.isLocal(state.provider) {
                Toggle(isOn: $state.autoStartBrain) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动启动本机服务")
                        note("本机地址没有服务应答时，Freefall 用所选模型和密钥启动一个。")
                    }
                }
            }
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return ("已连接", P.landed)
            case .connecting: return ("连接中", P.hold)
            case .unreachable: return ("连接失败", P.cutaway)
            case .captureFailed: return ("录屏失败", P.cutaway)
            case .off: return ("待命", P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2).fixedSize()
        }
    }

    @ViewState var keyDraft = ""
    @ViewState var keyAccount = "OPENAI_API_KEY"
    @ViewState var keySaved = false
    @ViewState var replacing = false
    @ViewState var saveFailed = false

    var models: some View {
        Form {
            brainSection
            Section(header: FormHeader("API 密钥")) {
                if LocalVision.isLocal(state.provider) {
                    // Nothing here asks the Keychain while the local provider is picked.
                    note("本机识屏不需要密钥，也不会读取钥匙串。选了云模型后，在这里填它的密钥。")
                } else {
                    apiKeys
                }
            }
            .id(keySaved)
        }
    }

    @ViewBuilder var apiKeys: some View {
        Picker("密钥", selection: $keyAccount) {
            ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
        }
        .onChange(of: keyAccount) { _, _ in
            replacing = false
            saveFailed = false
            keyDraft = ""
        }
        if KeychainStore.has(account: keyAccount) && !replacing {
            LabeledContent("已存入钥匙串") {
                Button("更换") { replacing = true }
            }
        } else {
            HStack {
                SecureField("粘贴密钥", text: $keyDraft)
                Button("保存") {
                    saveFailed = !KeychainStore.save(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines), account: keyAccount)
                    guard !saveFailed else { return }
                    replacing = false
                    keyDraft = ""
                    keySaved.toggle()
                    state.brainSettingsChanged()
                }.disabled(keyDraft.isEmpty)
            }
        }
        if saveFailed { Text("没能存入钥匙串，请再试一次。").foregroundStyle(.red) }
        note("密钥只保存在登录钥匙串里，不写入文件。Freefall 只把它交给自己在这台 Mac 上启动的服务；你自己启动的服务读取环境变量。")
    }

    var safety: some View { Form { safetySection } }

    var privacy: some View {
        Form {
            Section(header: FormHeader("屏幕画面")) {
                note("发出指令后才连接并开始录屏，预演也会录屏。本机识屏每条指令单独连接，画面只在这台 Mac 上处理，指令结束就断开并停止录屏；云模型在连接期间持续录屏，画面可能发送到所选服务。")
                Toggle("让模型看到 Freefall 自己", isOn: $state.letModelSeeFreefall)
                note("关闭时，小助手、提示条和弹窗不会出现在录屏里。")
            }
            Section(header: FormHeader("权限")) {
                ScreenPermissionView(access: state.screenAccess)
                permissionRow("辅助功能", permissions.accessibility, "Privacy_Accessibility")
                permissionRow("输入监控", permissions.inputMonitoring, "Privacy_ListenEvent")
                permissionRow("麦克风", permissions.microphone, "Privacy_Microphone")
                permissionRow("语音识别", permissions.speech, "Privacy_SpeechRecognition")
            }
        }
        .onAppear { permissions.refresh() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in permissions.refresh() }
    }

    func permissionRow(_ name: String, _ ok: Bool, _ pane: String) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                Button("打开") { PermissionsModel.open(pane) }
            }
        }
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader("按键")) {
                if let key = state.talkKey { LabeledContent("按住说话") { Keycap(text: key.label) } }
                LabeledContent("提交草稿") { Keycap(text: "Return") }
                LabeledContent("全部停止") { Keycap(text: "Esc Esc") }
                LabeledContent("取消待确认的操作") { Keycap(text: "Esc") }
                note(state.hotkeyNote ?? "按住 \(state.talkLabel) 说话，松开后文字出现在菜单栏弹窗的草稿里；核对后按回车提交。也可以点弹窗里的麦克风。")
            }
        }
    }

    var voice: some View {
        Form {
            Section(header: FormHeader("语音")) {
                LabeledContent("识别") { Text("普通话（zh-CN），仅设备端").foregroundStyle(P.ink2) }
                LabeledContent("麦克风") { Text("系统默认").foregroundStyle(P.ink2) }
                LabeledContent("单次最长") { Text("\(Int(Dictation.maxSeconds)) 秒").foregroundStyle(P.ink2) }
                note("按住快捷键或点麦克风开始听写。语音在这台 Mac 上转成文字、填进草稿，由你修改并确认后才发送。")
                note("没有授权，或这台 Mac 不支持设备端普通话识别时，语音不可用，可直接打字。权限只在你按住说话、点麦克风或在引导里点“授权语音”时询问。")
            }
            Section(header: FormHeader("实时模式")) {
                note("仅云模型可用，需在弹窗里手动打开。打开后麦克风音频和屏幕画面会持续发送给所选服务；本机识屏没有实时模式。")
            }
        }
    }

    private var buildLabel: String {
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return "源码运行"
        }
        return "本机试用版（\(build)）"
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    DropMark(size: 36)
                    VStack(alignment: .leading) {
                        Text("Freefall").font(T.title)
                        Text("版本 \(Freefall.version) · 一起做 · \(buildLabel)").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
        }
    }
}
