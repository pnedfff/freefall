import FreefallCore
import FreefallKit
import SwiftUI

private typealias P = Theme.Palette
private typealias T = Theme.Typography

struct PracticeView: View {
    @ObservedObject var model: PracticeModel
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var session: TogetherSession { model.session }
    private var empty: Bool { model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var takingOver: Bool { model.paused && !empty }
    private var hasTrail: Bool { model.lesson == .stack || !session.suspendedTasks.isEmpty }
    private var canInsert: Bool {
        session.canInterpose && !TogetherGuide.isQuestion(model.draft) && !session.awaitingCorrection
    }
    private var returningTo: String? {
        if case .find(let target) = session.returningJob?.step { return target }
        return nil
    }
    private var caption: String {
        if model.stopped { return "演示已停止" }
        if let target = returningTo { return "接着找「" + target + "」" }
        return model.transcript.isEmpty ? model.lesson.command : model.transcript
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            lessons
            VStack(spacing: 12) {
                PracticeStage(desktop: model.desktop, text: caption,
                              playing: model.playback == .playing && returningTo == nil,
                              paused: model.paused, hasTrail: hasTrail, returning: returningTo != nil)
                if hasTrail { PracticeTrail(model: model).frame(height: 42) }
            }
            Group {
                if let confirm = model.review { review(confirm) }
                else { response }
            }
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: session.phase)
            VStack(alignment: .leading, spacing: 9) {
                composer
                suggestions
            }
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 11, weight: .medium))
                Text(model.voiceFailed ? "配音暂时无法播放，仍可看文字演示。" :
                        "只在模拟窗口练习。不开麦，不读取真实应用或剪贴板。")
                    .font(T.callout)
            }
            .foregroundStyle(P.ink2)
        }
        .foregroundStyle(P.ink)
        .padding(.horizontal, 22).padding(.vertical, 19)
        .frame(width: 570)
        .background(P.surface)
        .onExitCommand { if model.busy || model.paused || session.confirm != nil { model.stop() } }
    }

    private var header: some View {
        HStack(spacing: 8) {
            DropShape().fill(Theme.Gradient.body(for: .idle))
                .frame(width: 23, height: 23).accessibilityHidden(true)
            Text("Freefall").font(.system(size: 18, weight: .bold))
            Text("离线练习").font(T.label).foregroundStyle(P.ink2)
                .padding(.horizontal, 8).padding(.vertical, 4).background(P.surfaceSunken, in: Capsule())
            Spacer()
            if model.hasVoice {
                Button(action: model.toggleVoice) {
                    Label(model.voiced ? "关闭配音" : "开启配音", systemImage: model.voiced ? "speaker.wave.2.fill" : "speaker.slash")
                        .font(T.callout).foregroundStyle(model.voiced ? P.canopyDeep : P.ink2)
                        .fixedSize().frame(height: 28).padding(.horizontal, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(model.voiced ? "立即静音" : "从下一句示例开始播放配音，不朗读你的草稿")
                .accessibilityLabel(model.voiced ? "关闭示例配音" : "开启示例配音")
            }
            Text("已完成 \(model.completed.count) / \(TogetherGuide.sequence.count)")
                .font(T.callout.monospacedDigit()).foregroundStyle(P.ink2)
            Button { model.reset() } label: {
                Label("重来", systemImage: "arrow.counterclockwise")
                    .font(T.label).foregroundStyle(P.ink)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(P.surfaceSunken, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("回到这一项的起点，保留已完成的进度")
        }
    }

    private var lessons: some View {
        HStack(spacing: 3) {
            ForEach(TogetherGuide.sequence, id: \.self) { topic in
                let chosen = topic == model.lesson
                let done = model.completed.contains(topic)
                Button {
                    typing = false
                    model.choose(topic)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: done ? "checkmark.circle.fill" : topic.symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(done ? P.landed : chosen ? P.canopyDeep : P.ink2)
                        Text(topic.rawValue).font(chosen ? T.headline : T.body)
                            .foregroundStyle(chosen ? P.ink : P.ink2)
                    }
                    .frame(maxWidth: .infinity).frame(height: 34)
                    .background {
                        if chosen {
                            RoundedRectangle(cornerRadius: 9).fill(P.surface)
                                .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .accessibilityValue(done ? "已完成" : "")
            }
        }
        .padding(3).background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain).accessibilityLabel("选择练习")
    }

    private var heading: String {
        if model.insertionIssue != nil { return "这句还没插队" }
        if takingOver { return "原任务已暂停" }
        if session.hint == .explore { return "可以这样试" }
        if session.awaitingCorrection { return "换成哪个目标？" }
        if model.paused && !session.canInterpose && !session.suspendedTasks.isEmpty {
            return "临时任务已停下"
        }
        if model.paused { return "已暂停，想换成什么？" }
        if model.stopped { return "已停止演示" }
        if model.busy {
            if let target = returningTo, let done = model.desktop.marks.last {
                return "已找到「" + done + "」，接着找「" + target + "」"
            }
            if model.lesson == .stack && session.phase == .paused && model.playback == .playing {
                return "听到插队，先留住当前进度"
            }
            if let active = session.items.first(where: { $0.state == .probing || $0.state == .running }) {
                return "正在" + active.step.words + "…"
            }
            if !session.items.isEmpty, session.items.last?.state == .done {
                return session.items.last?.note ?? "正在模拟说话"
            }
            return session.phase == .working ? session.status : "正在模拟说话…"
        }
        if model.reachedGoal {
            if model.completed.count == TogetherGuide.sequence.count { return "全部场景都完成了" }
            switch model.lesson {
            case .stack: return "三件事都完成了，最后找到了「搜索」"
            case .revise: return "已从「今天」改到「明天」"
            case .tab: return "已找到项目看板上的交付日期"
            case .locate: return "确认后，搜索框打开了"
            case .carry: return "已把选区写进模拟备忘录"
            }
        }
        if model.first { return model.lesson.title }
        return session.status
    }

    private var detail: String {
        if let issue = model.insertionIssue { return issue }
        if takingOver {
            return canInsert ? "插队做完会回来。改做这句会替换当前任务。" : "按回车改做这句。继续原任务会保留草稿。"
        }
        if session.hint == .explore { return session.status }
        if session.awaitingCorrection {
            if let target = model.replacement { return "直接输入「" + target + "」就行，不必重复整句话。" }
            return "直接输入新目标，或换一句完整指令。"
        }
        if model.paused && !session.canInterpose && !session.suspendedTasks.isEmpty {
            return session.status
        }
        if model.paused {
            return session.canInterpose ? "输入临时任务后点「插队」，或点「继续」接着做。" : "点「继续」接着做，或直接输入新的指令。"
        }
        if model.stopped { return "剩下的步骤已取消。可以重新演示，也可以自己输入。" }
        if model.busy && session.suspendedTasks.last?.manual == true {
            return "完成后点「继续」回到上一件，或点 × 移除它。"
        }
        if model.busy && !session.suspendedTasks.isEmpty {
            return "做完会自动回来。点待续任务旁的 × 可跳过它。"
        }
        if model.busy && model.lesson == .stack && model.playback == .idle && session.canInterpose {
            return "选下面的下一件事，再点「插队」。"
        }
        if model.busy { return "点「暂停」或直接打字，就能换目标。" }
        if model.reachedGoal { return model.lesson.takeaway }
        if model.first { return model.lesson.lead }
        if case .next(let phrase) = session.hint { return "接着试「" + phrase + "」。也可以自己改写。" }
        if session.items.last?.state == .failed { return "可以修改刚才那句，或换个示例。" }
        return "可以接着说下一步，或换个场景。"
    }

    private var response: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text(heading).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                Text(detail).font(T.body).foregroundStyle(P.ink2)
                    .fixedSize(horizontal: false, vertical: true).lineLimit(3)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if model.paused || model.busy {
                Button("停止") { model.stop() }.buttonStyle(PracticeButton(primary: false))
                if takingOver {
                    Button("继续原任务") { model.resume() }.buttonStyle(PracticeButton(primary: false))
                } else {
                    Button { if model.paused { model.resume() } else { model.pause() } } label: {
                        Label(model.paused ? "继续" : "暂停", systemImage: model.paused ? "play.fill" : "pause.fill")
                    }.buttonStyle(PracticeButton(primary: true))
                }
            } else if model.reachedGoal, let next = model.next {
                Button { model.choose(next) } label: {
                    HStack(spacing: 6) { Text("下一项"); Image(systemName: "arrow.right") }
                }
                .buttonStyle(PracticeButton(primary: true))
            } else {
                Button {
                    typing = false
                    model.start()
                } label: {
                    Label(model.first ? "看演示" : "再演示", systemImage: "play.fill")
                }
                .buttonStyle(PracticeButton(primary: true))
                .help("分段模拟说话，可以随时打断。不执行输入框里的草稿。")
            }
        }
    }

    private func review(_ question: PracticeModel.Review) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("等你确认").font(T.label).foregroundStyle(P.canopyDeep)
                ViewThatFits(in: .vertical) {
                    Text(question.prompt.summary + "？").font(T.headline).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        Text(question.prompt.summary + "？").font(T.headline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: 44, alignment: .topLeading)
            }
            Spacer(minLength: 0)
            Button("取消") { model.answer(question, false) }.buttonStyle(PracticeButton(primary: false))
            Button("确认") { model.answer(question, true) }.buttonStyle(PracticeButton(primary: true))
        }
    }

    private var prompt: String {
        if session.awaitingCorrection { return "输入新目标，按回车" }
        if model.busy { return "随时插一句，打字就会暂停" }
        return "自己试一句，回车练习"
    }

    private var composer: some View {
        HStack(spacing: 9) {
            Image(systemName: "text.cursor").font(.system(size: 15)).foregroundStyle(P.ink2).accessibilityHidden(true)
            TextField(prompt, text: Binding(get: { model.draft }, set: model.edit))
                .textFieldStyle(.plain).font(.system(size: 14)).focused($typing)
                .onSubmit(submit).accessibilityLabel("输入练习指令")
            if !model.draft.isEmpty {
                Button { model.edit("") } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(P.ink2) }
                    .buttonStyle(.plain).accessibilityLabel("清空草稿")
            }
            if takingOver {
                Button("改做这句", action: submit).buttonStyle(PracticeButton(primary: !canInsert))
                if canInsert {
                    Button {
                        model.interpose()
                        typing = !model.draft.isEmpty
                    } label: {
                        Label("插队", systemImage: "arrow.turn.up.left")
                    }
                    .buttonStyle(PracticeButton(primary: true))
                    .help("先做这件，完成后自动回来。⌘↩")
                    .keyboardShortcut(.return, modifiers: .command)
                }
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 27))
                        .foregroundStyle(empty ? P.ink3.opacity(0.5) : P.canopy)
                }
                .buttonStyle(.plain).disabled(empty).accessibilityLabel("提交练习指令")
            }
        }
        .padding(.leading, 14).padding(.trailing, 9).frame(height: 46)
        .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(typing ? P.canopy : P.hairline, lineWidth: 1))
    }

    private func submit() {
        guard !empty else { return }
        typing = false
        model.submit()
    }

    private var suggestions: some View {
        HStack(spacing: 8) {
            if session.confirm != nil {
                Text("核对模拟窗口和内容。取消或超时都不会执行。")
                    .font(T.callout).foregroundStyle(P.ink2)
            } else if !model.canFill {
                Text("已保留你的草稿。回车练习，或清空后选择示例。")
                    .font(T.callout).foregroundStyle(P.ink2)
            } else if model.lesson == .stack && session.hint != .explore && !session.awaitingCorrection {
                if session.canInterpose {
                    chip("日历 · 明天", phrase: "切到日历，查找明天")
                    chip("AGY · 项目", phrase: "切到 AGY，查找项目")
                    chip("浏览器 · 搜索", phrase: model.lesson.command)
                } else {
                    chip("填入示例", phrase: model.lesson.command)
                    chip("切到 AGY", phrase: "切到 AGY")
                    chip("你能做什么", phrase: "你能做什么")
                }
            } else if session.hint == .explore {
                switch model.desktop.front {
                case SampleDesktop.calendar: chip("查找 明天", phrase: "查找 明天")
                case SampleDesktop.editor: chip("查找 项目", phrase: "查找 项目")
                case SampleDesktop.notes: chip("输入 你好", phrase: "输入 你好")
                default: chip("查找 搜索", phrase: "查找 搜索")
                }
                chip("找回项目看板", phrase: TogetherGuide.tab.command)
                if model.desktop.front != SampleDesktop.editor { chip("切到 AGY", phrase: "切到 AGY") }
                else { chip("切到日历", phrase: "切到日历") }
            } else {
                if let target = model.replacement {
                    chip(target, phrase: target)
                } else if model.reachedGoal && (model.lesson == .revise || model.lesson == .tab) {
                    chip("换一个", phrase: "换一个")
                } else if model.paused || model.busy {
                    if session.items.contains(where: { $0.step == .find("今天") && $0.state == .done }) {
                        chip("改成明天", phrase: "改成明天")
                    } else {
                        chip("改找明天", phrase: "切到日历，查找明天")
                    }
                } else if case .edit(let text) = session.hint {
                    chip("修改标签名", phrase: text)
                } else if case .next(let text) = session.hint, !model.reachedGoal {
                    chip(text, phrase: text)
                } else {
                    chip("填入示例", phrase: model.lesson.command)
                }
                chip("切到 AGY", phrase: "切到 AGY")
                chip("你能做什么", phrase: "你能做什么")
            }
        }
        .frame(height: 27)
    }

    private func chip(_ title: String, phrase: String) -> some View {
        Button {
            model.fill(phrase)
            typing = true
        } label: {
            HStack(spacing: 5) {
                Text(title).font(T.callout)
                Image(systemName: "arrow.up.left").font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(P.ink2).padding(.horizontal, 10).frame(height: 26)
            .background(P.surfaceSunken, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).help("只填入，不执行：" + phrase)
    }
}

private struct PracticeButton: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(T.headline).fixedSize().padding(.horizontal, 15).frame(height: 35)
            .foregroundStyle(primary ? Color.white : P.ink)
            .background {
                RoundedRectangle(cornerRadius: 10).fill(primary ? P.canopy : P.surfaceSunken)
                    .shadow(color: primary ? P.canopy.opacity(0.24) : .clear, radius: 5, y: 2)
            }
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
