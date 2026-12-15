import FreefallClient
import FreefallCore
import SwiftUI

/// History: tasks by day, each action with its six clocks
/// (See, Send, Think, Act, App, Check). 780 x 520.
struct HistoryView: View {
    @ObservedObject var state: AppState
    @ViewState var selection: String?
    @ViewState var query = ""
    @ViewState var editingRetry: HistoryRetry?

    var filtered: [TaskRecord] {
        query.isEmpty ? state.tasks : state.tasks.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    var groups: [(String, [TaskRecord])] {
        let cal = Calendar.current
        var today: [TaskRecord] = [], yesterday: [TaskRecord] = [], earlier: [TaskRecord] = []
        for t in filtered {
            if cal.isDateInToday(t.started) { today.append(t) } else if cal.isDateInYesterday(t.started) { yesterday.append(t) } else { earlier.append(t) }
        }
        return [("今天", today), ("昨天", yesterday), ("更早", earlier)].filter { !$0.1.isEmpty }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(groups, id: \.0) { g in
                    Section(g.0) {
                        ForEach(g.1) { t in row(t).tag(t.id) }
                    }
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "搜索任务")
            .navigationSplitViewColumnWidth(230)
        } detail: {
            if let t = state.tasks.first(where: { $0.id == selection }) ?? state.tasks.first(where: { $0.state != "active" }) ?? state.tasks.first {
                detail(t)
            } else {
                Text("还没有任务").font(T.body).foregroundStyle(P.ink2)
            }
        }
        .tint(P.canopy)
        .frame(width: 780, height: 520)
        .onChange(of: selection) { _, _ in editingRetry = nil }
        .onChange(of: state.provider) { _, _ in editingRetry = nil }
        .onChange(of: state.lastRetry?.result) { _, id in
            if let id, selection == state.lastRetry?.source { selection = id }
        }
        .onAppear {
            if selection == nil { selection = (state.tasks.first { $0.state != "active" } ?? state.tasks.first)?.id }
        }
    }

    func row(_ t: TaskRecord) -> some View {
        HStack(spacing: 8) {
            StepGlyph(status: t.state == "active" ? .active : t.landed ? .done : .failed)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(T.body).foregroundStyle(selection == t.id ? Color.white : P.ink).lineLimit(1)
                Text(t.started.formatted(date: .omitted, time: .shortened)).font(T.caption)
                    .foregroundStyle(selection == t.id ? Color.white.opacity(0.85) : P.ink3)
            }
            Spacer()
            Text(formatDuration(t.duration)).font(T.mono.monospacedDigit())
                .foregroundStyle(selection == t.id ? Color.white.opacity(0.85) : P.ink3)
        }
        .frame(height: 34)
        .accessibilityElement(children: .combine)
    }

    func detail(_ t: TaskRecord) -> some View {
        let scale = max(1, t.steps.map(\.totalMs).max() ?? 1)
        let waited = t.steps.compactMap(\.waitedMs).reduce(0, +)
        let replayIssue = LocalVision.draftIssue(t.title, provider: state.provider)
        let chatForm = t.retry(for: state.provider)?.usesWeChat == true
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.title).font(T.title).foregroundStyle(P.ink)
                    Text(meta(t, waited: waited)).font(T.caption).foregroundStyle(P.ink2)
                }
                if let replayIssue, editingRetry == nil {
                    Label(chatForm ? "在微信复制表格文件或拖入附件，核对后再交给 Codex。" : replayIssue, systemImage: "info.circle")
                        .font(T.body).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                }
                if !chatForm && !t.displayNotes.isEmpty && (t.displayNotes.count != 1 || t.displayNotes.first != replayIssue) {
                    Text(t.displayNotes.joined(separator: " ")).font(T.body).foregroundStyle(P.ink2)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
                }
                if !t.steps.isEmpty { legend }
                VStack(spacing: 0) {
                    ForEach(Array(t.steps.enumerated()), id: \.1.id) { i, s in
                        actionRow(i + 1, s, scale: scale)
                        if i < t.steps.count - 1 { Divider().overlay(P.hairline) }
                    }
                }
                if let request = editingRetry, request.id == t.id {
                    RetryEditor(state: state, request: request, text: request.title) { editingRetry = nil }
                        .id(request.id)
                } else {
                    HStack(spacing: 10) {
                        if let request = t.retry(for: state.provider) {
                            Button {
                                request.select(in: state, editor: $editingRetry)
                            } label: {
                                Label(request.action == .preview ? "预演重试" : request.label, systemImage: request.symbol)
                            }
                            .buttonStyle(PrimaryButton()).disabled(state.retryBusy)
                            .opacity(state.retryBusy ? 0.5 : 1)
                        }
                        if replayIssue != nil && !chatForm {
                            Button(state.formIsOpen ? "返回填表窗口" : "交给 Codex") { state.openCodexForm(t.title) }
                                .buttonStyle(SecondaryButton()).disabled(!state.canOpenForm)
                        }
                        Button("复制日志") {
                            let log = t.steps.map { "\($0.line)\t\(String(format: "%.2f s", $0.totalMs / 1000))" }.joined(separator: "\n")
                            let detail = log.isEmpty ? (t.displayNotes.last ?? replayIssue ?? "没有执行步骤") : log
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(detail, forType: .string)
                        }.buttonStyle(SecondaryButton())
                    }
                    if state.retrySourceID == t.id {
                        ProgressView("正在重新预演").controlSize(.small)
                    } else if let failure = state.retryFailure, failure.id == t.id {
                        Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                            .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
                    } else if state.retryBusy && t.retry(for: state.provider) != nil {
                        Text("当前操作结束后可重试。").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(P.surface)
    }

    func meta(_ t: TaskRecord, waited: Double) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(t.started) ? "今天" : cal.isDateInYesterday(t.started) ? "昨天"
            : t.started.formatted(.dateTime.day().month(.abbreviated))
        let mode = InputMode(rawValue: t.mode)?.title ?? t.mode
        var s = "\(day) \(t.started.formatted(date: .omitted, time: .shortened)) · \(mode) · \(t.steps.count) 步 · \(String(format: "%.1f 秒", t.duration))"
        if waited > 0 { s += String(format: "，其中等你确认 %.1f 秒", waited / 1000) }
        return s
    }

    static let clockNames = ["观察", "传输", "思考", "执行", "应用", "核对"]
    static let clockColors: [Color] = [P.ink3, P.ink3.opacity(0.5), P.canopy, P.canopyHi.opacity(0.6), P.sky, P.sky.opacity(0.45)]

    var legend: some View {
        HStack(spacing: 12) {
            ForEach(0..<6) { i in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Self.clockColors[i]).frame(width: 8, height: 8)
                    Text(Self.clockNames[i]).font(T.caption).foregroundStyle(P.ink2)
                }
            }
            HStack(spacing: 4) {
                Hatch().frame(width: 8, height: 8).clipShape(RoundedRectangle(cornerRadius: 2))
                Text("等你确认").font(T.caption).foregroundStyle(P.ink2)
            }
        }
        .accessibilityHidden(true)
    }

    func actionRow(_ n: Int, _ s: Step, scale: Double) -> some View {
        let values = [s.see, s.send, s.think, s.act, s.app, s.check].map { $0 ?? 0 }
        let width: Double = 180  // leave room for the sidebar and elapsed time at 780 pt
        return HStack(spacing: 10) {
            Text("\(n)").font(T.mono).foregroundStyle(P.ink3).frame(width: 16, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.line).font(T.mono).foregroundStyle(P.ink).lineLimit(1)
                Text(s.text).font(T.caption).foregroundStyle(P.ink3).lineLimit(1)
            }
            .frame(width: 170, alignment: .leading)
            Image(systemName: s.ok ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(s.ok ? P.canopy : P.cutaway)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 1) {
                    ForEach(0..<6) { i in
                        let w = max(0, values[i] / scale * width)
                        if w > 0 {
                            if i == 3, let waited = s.waitedMs, waited > 0 {
                                let ww = min(w, waited / scale * width)
                                HStack(spacing: 0) {
                                    RoundedRectangle(cornerRadius: 2).fill(Self.clockColors[3]).frame(width: max(1, w - ww))
                                    Hatch().frame(width: ww).clipShape(RoundedRectangle(cornerRadius: 2))
                                }
                            } else {
                                RoundedRectangle(cornerRadius: 2).fill(Self.clockColors[i]).frame(width: max(1.5, w))
                            }
                        }
                    }
                }
                .frame(width: width, height: 10, alignment: .leading)
                if let waited = s.waitedMs, waited > 0 {
                    Text(String(format: "等你确认 %.1f 秒", waited / 1000)).font(.system(size: 9.5)).foregroundStyle(P.hold)
                }
            }
            .help(zip(Self.clockNames, values).map { "\($0) \(Int($1)) ms" }.joined(separator: "  "))
            Spacer()
            Text(String(format: "%.2f s", s.totalMs / 1000)).font(T.monoStrong.monospacedDigit()).foregroundStyle(P.ink)
                .fixedSize().frame(width: 58, alignment: .trailing)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(n) 步，\(s.text)，\(String(format: "%.1f", s.totalMs / 1000)) 秒：思考 \(Int(s.think ?? 0)) 毫秒，执行 \(Int(s.act ?? 0)) 毫秒")
    }
}

/// Amber diagonal stripes for time spent waiting on a confirmation.
struct Hatch: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(P.hold.opacity(0.25)))
            var x: CGFloat = -size.height
            while x < size.width {
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                ctx.stroke(p, with: .color(P.hold), lineWidth: 1.6)
                x += 4
            }
        }
    }
}
