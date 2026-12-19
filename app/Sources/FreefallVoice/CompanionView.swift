import AppKit
import SwiftUI
import FreefallKit

private typealias LocalState<Value> = SwiftUI.State<Value>

struct VoicePanelView: View {
    @ObservedObject var state: VoiceConversation
    var hotkey = false
    var microphone: () -> Void
    var settings: () -> Void
    var close: () -> Void
    var resize: (CGFloat) -> Void = { _ in }
    @FocusState private var typing: Bool
    @LocalState private var copied = ""
    @LocalState private var showMath = false
    @Environment(\.colorScheme) private var scheme
    static let width: CGFloat = 474

    private var blue: Color { scheme == .dark ? Color(red: 0.45, green: 0.78, blue: 1) : Color(red: 0.05, green: 0.31, blue: 0.72) }
    private var soft: Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.045) }
    private var empty: Bool { state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var minimal: Bool {
        state.listening && !typing && empty && state.review == nil && state.card == nil &&
        state.held.isEmpty && !state.showingHelp && state.phase != .failed && state.phase != .question
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if !minimal {
                title
                if let item = state.review { confirmation(item) }
                else if let card = state.card { answer(card) }
                else if state.showingHelp { guide }
                if !state.held.isEmpty { pending }
                if state.review == nil && !state.showingHelp { response }
                textBar
                if !state.presenting && empty && !state.showingHelp { starters }
            } else {
                listeningBar
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, minimal ? 12 : 17).padding(.vertical, minimal ? 11 : 15)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.95))
        .background(.ultraThickMaterial).clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.height, initial: true) { _, h in
                DispatchQueue.main.async { resize(h) }
            }
        })
        .onExitCommand { if state.canStop { state.cancel(clearStack: true) } else { close() } }
    }

    private var title: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(LinearGradient(colors: [.indigo, .blue, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "waveform").font(.system(size: 15, weight: .semibold)).foregroundColor(.white)
            }
            .frame(width: 27, height: 27)
            Text("随声").font(.system(size: 16, weight: .semibold))
            HStack(spacing: 4) {
                Circle().fill(state.ready ? Color.teal : Color.secondary).frame(width: 6, height: 6)
                Text(state.warming ? "正在加载本机模型" : state.listening ? "正在聆听 · 本机" : "本机 · Qwen3.5 4B")
            }
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            if state.canStop {
                Button { state.cancel(clearStack: true) } label: {
                    Label("停止", systemImage: "stop.fill").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.red).padding(.horizontal, 8).frame(height: 25)
                        .background(Color.red.opacity(0.08), in: Capsule())
                }.buttonStyle(.plain)
            }
            icon(state.showingHelp ? "chevron.up" : "questionmark.circle", "使用示例") { state.showHelp() }
            icon("gearshape", "权限与本机设置", action: settings)
            icon("xmark", "收起并停止聆听", action: close)
        }
    }

    private func icon(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 23, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private var response: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !state.heard.isEmpty && state.card == nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(state.heard).font(.system(size: 16, weight: .medium)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if state.canCorrect { correct }
                }
            }
            if state.actions.count > 1 && state.card == nil {
                HStack(spacing: 6) {
                    ForEach(state.actions.indices, id: \.self) { i in
                        if i > 0 { Image(systemName: "chevron.right").font(.system(size: 10)) }
                        Text(state.actions[i].title).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(i == state.cursor ? blue : Color.secondary)
                    }
                }.font(.system(size: 12, weight: .medium))
            }
            HStack(alignment: .center, spacing: 8) {
                if state.phase == .failed { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.orange) }
                Text(state.line)
                    .font(!state.presenting ? .system(size: 18, weight: .semibold) : .system(size: 13))
                    .foregroundStyle(!state.presenting || state.phase == .failed ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if state.needsPermission {
                    Button("去设置", action: settings).buttonStyle(.plain).foregroundStyle(blue)
                }
            }
        }
    }

    private var microphoneButton: some View {
        Button { typing = false; microphone() } label: {
            ZStack {
                Circle().fill(LinearGradient(colors: state.listening ? [.teal,.blue] : [.blue,.indigo],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: state.openingMic ? "ellipsis" : state.listening ? "waveform" : "mic.fill")
                    .font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
            }.frame(width: 35, height: 35)
        }.buttonStyle(.plain)
        .accessibilityLabel(state.listening ? "关闭麦克风" : "开始连续说话")
        .help(state.listening ? "关闭麦克风" : (hotkey ? "开始连续说话  ⌥⇧空格" : "开始连续说话"))
    }

    private var textBar: some View {
        HStack(spacing: 10) {
            microphoneButton
            TextField(state.openingMic ? "正在准备麦克风…" : state.listening ? (state.partial.isEmpty ? "正在听…也可以直接打字" : state.partial) : "说一句，或在这里输入",
                      text: Binding(get: { state.draft }, set: state.edit))
                .textFieldStyle(.plain).font(.system(size: 15)).focused($typing)
                .onSubmit { typing = false; state.sendDraft() }.accessibilityLabel("随声指令")
            if !empty {
                if state.canInterpose {
                    Button("插队") { typing = false; state.sendDraft(first: true) }
                        .font(.system(size: 13, weight: .semibold)).buttonStyle(.plain).foregroundStyle(blue)
                        .keyboardShortcut(.return, modifiers: .command)
                }
                Button { typing = false; state.sendDraft() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 27)).foregroundStyle(blue)
                }.buttonStyle(.plain).accessibilityLabel("提交指令")
            } else if hotkey && !state.listening {
                Text("⌥ ⇧ 空格").font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 7).frame(height: 23).foregroundStyle(.secondary)
                    .background(soft, in: RoundedRectangle(cornerRadius: 6)).help("唤起随声并开始说话")
            }
        }
        .padding(.leading, 7).padding(.trailing, 11).frame(height: 49)
        .background(soft, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(typing ? blue.opacity(0.6) : .clear))
    }

    private var listeningBar: some View {
        HStack(spacing: 12) {
            microphoneButton
            VStack(alignment: .leading, spacing: 4) {
                Text(!state.partial.isEmpty ? state.partial : state.heard.isEmpty ? state.line : state.heard)
                    .font(.system(size: 15, weight: .semibold)).lineLimit(2).truncationMode(.head)
                HStack(spacing: 8) {
                    VoiceWave(level: state.level, active: state.busy)
                    Text(!state.partial.isEmpty ? "正在听" : state.heard.isEmpty ? "本机识别" : state.line)
                        .font(.system(size: 12)).lineLimit(1).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if state.canStop {
                icon("stop.fill", "停止当前任务") { state.cancel() }
            }
            icon("keyboard", "改用打字") { state.silence(); typing = true }
            icon("xmark", "结束", action: close)
        }
    }

    private func chip(_ text: String, _ command: String) -> some View {
        Button { if empty { state.edit(command); typing = true } } label: {
            HStack(spacing: 5) {
                Text(text).lineLimit(1)
                Image(systemName: "arrow.up.left").font(.system(size: 10))
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 28)
                .background(blue.opacity(0.07), in: Capsule()).foregroundStyle(blue)
        }.buttonStyle(.plain).disabled(!empty).help("填入示例，不会直接执行")
    }

    private var starters: some View {
        HStack(spacing: 6) {
            chip("写条邀请", "写一条轻松的读书会邀请，周六下午三点在二楼，50 字以内")
            chip("读懂这页", "我只有一分钟，把这页最关键的结论列出来")
            chip("跨应用整理", "把选中的内容整理成清单，再放到备忘录")
        }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 9) {
            guideRow("text.alignleft", "说目的", "把我选的这段改成发给客户的口气，数字别动")
            guideRow("arrow.uturn.backward", "接着说", "还是太长了，压到两行，换成英文")
            guideRow("arrow.triangle.branch", "串起来", "先打开浏览器，往下翻一页，再概括这页")
            guideRow("clock.arrow.circlepath", "先搁下", "这一步先留着，我先去看下日历，一会儿再回来")
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "square.and.pencil").frame(width: 17).foregroundStyle(blue)
                Text("听写").fontWeight(.medium).frame(width: 48, alignment: .leading)
                Text("放好光标，说「开始听写」；说「停止听写」退出。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.system(size: 13))
            Text("说「停」打断。除听写外，点击和写入都要确认，消息只拟稿。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }.padding(12).background(soft, in: RoundedRectangle(cornerRadius: 12))
    }

    private func guideRow(_ symbol: String, _ title: String, _ example: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).frame(width: 17).foregroundStyle(blue)
            Text(title).fontWeight(.medium).frame(width: 48, alignment: .leading)
            Button {
                guard empty else { return }
                state.edit(example)
                typing = true
            } label: {
                Text(example).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(!empty)
        }.font(.system(size: 13))
    }

    private var correct: some View {
        Button {
            state.correctHeard()
            typing = true
        } label: {
            Label("改一下", systemImage: "pencil").font(.system(size: 12, weight: .medium)).fixedSize()
        }.buttonStyle(.plain).foregroundStyle(blue).help("先放回输入框，改好再提交")
    }

    private func answer(_ card: VoiceCard) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Text(card.title).font(.system(size: 15, weight: .semibold))
                if !card.source.isEmpty && card.source != card.title {
                    Text(card.source).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                icon("xmark.circle", "收起结果") { state.dismissCard() }
            }
            if state.fromSpeech && !state.heard.isEmpty && !state.busy {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                    Text(state.heard).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if state.canCorrect { correct }
                }.font(.system(size: 13)).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .vertical) {
                Text(card.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                ScrollView { Text(card.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
            }
            .lineSpacing(4).frame(maxWidth: .infinity, maxHeight: 212, alignment: .leading)
            if !state.busy {
                HStack(spacing: 14) {
                    Button {
                        NSPasteboard.general.clearContents()
                        if NSPasteboard.general.setString(card.text, forType: .string) { copied = card.text }
                    } label: { Label(copied == card.text ? "已复制" : "复制", systemImage: "doc.on.doc") }
                    Button { state.requestInsertion() } label: { Label("写到光标处", systemImage: "text.cursor") }
                    if !card.calculations.isEmpty {
                        Button { showMath.toggle() } label: { Label(showMath ? "收起算式" : "核对算式", systemImage: "plus.forwardslash.minus") }
                    }
                }.buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(blue)
                if showMath && !card.calculations.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(card.calculations.indices, id: \.self) { i in Text(card.calculations[i].line) }
                    }.font(.system(size: 13)).monospacedDigit().textSelection(.enabled)
                }
            }
        }.padding(13).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
    }

    private func confirmation(_ item: VoiceReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).font(.system(size: 16, weight: .semibold))
            ViewThatFits(in: .vertical) {
                Text(item.text).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(item.text).frame(maxWidth: .infinity, alignment: .leading) }
            }.lineSpacing(3).frame(maxWidth: .infinity, maxHeight: 170, alignment: .leading)
            if state.canInterpose {
                Text(state.canRevise ? "还可以说「再短一点」或「先看一下日历，等会儿回来」。" : "临时有事？试试说「先看一下日历，等会儿回来」。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 9) {
                Text(state.line).font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { state.cancel() }.buttonStyle(.plain)
                Button { state.approve(item.id) } label: {
                    Text("确认").font(.system(size: 13, weight: .semibold)).foregroundStyle(scheme == .dark ? Color.black : Color.white)
                        .padding(.horizontal, 13).frame(height: 29).background(blue, in: Capsule())
                }.buttonStyle(.plain).disabled(state.busy).opacity(state.busy ? 0.45 : 1)
            }
        }.padding(13).background(blue.opacity(0.085), in: RoundedRectangle(cornerRadius: 13))
    }

    private var pending: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("待续 \(state.held.count)").font(.system(size: 12, weight: .semibold))
                Spacer()
                if state.review == nil && (!state.busy || state.phase == .glance) {
                    Button(state.phase == .glance ? "现在返回" : "继续") { state.resume() }
                        .buttonStyle(.plain).foregroundStyle(blue)
                }
            }
            ForEach(state.held.reversed(), id: \.id) { job in
                HStack {
                    Text((job.app?.name ?? "") + " · " + job.step.title).lineLimit(1)
                    Spacer()
                    icon("xmark.circle", "移除这一件") { state.discard(job.id) }
                }
            }
        }.font(.system(size: 13)).padding(10).background(soft, in: RoundedRectangle(cornerRadius: 11))
    }
}

struct VoiceWave: View {
    let level: Double
    let active: Bool
    @Environment(\.accessibilityReduceMotion) var reduced
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduced)) { time in
            Canvas { context, frame in
                for j in 0..<19 {
                    let x = Double(j) / 18
                    let y = sin(x * 11 - time.date.timeIntervalSinceReferenceDate * 6)
                    let power = (0.24 + min(1, level) * 0.76) * (active ? 0.9 : 1)
                    let h = 2.5 + (12 + y * 8) * power * sin(.pi * x)
                    let rect = CGRect(x: x * (frame.width - 2.5), y: (frame.height - h) / 2, width: 2.5, height: h)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(Color(hue: 0.49 + 0.22 * x, saturation: 0.78, brightness: 0.9)))
                }
            }
        }.frame(width: 62, height: 16)
    }
}
