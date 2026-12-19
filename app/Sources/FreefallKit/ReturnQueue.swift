import FreefallCore
import SwiftUI

/// The next task to resume comes first. Pressing × discards that frame,
/// not the active request. Never display the text of an input or selection.
package struct ReturnQueue: View {
    private typealias P = Theme.Palette
    private typealias T = Theme.Typography
    private let tasks: [TogetherSession.SuspendedTask]
    private let compact: Bool
    private let waiting: Bool
    private let discard: (Int) -> Void

    package init(_ session: TogetherSession, compact: Bool, discard: @escaping (Int) -> Void) {
        tasks = Array(session.suspendedTasks.reversed())
        self.compact = compact
        waiting = session.phase == .paused && !session.canInterpose
        self.discard = discard
    }

    package var body: some View {
        if !tasks.isEmpty {
            Group {
                if compact {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            count
                            Text(returnHint).foregroundStyle(P.ink2).font(T.callout)
                        }
                        ForEach(tasks, id: \.id) { entry($0) }
                    }
                } else {
                    HStack(spacing: 10) {
                        count
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(tasks, id: \.id) { task in
                                    if task.id != tasks.first?.id {
                                        Image(systemName: "arrow.right").foregroundStyle(P.ink2).font(T.caption)
                                    }
                                    entry(task).frame(maxWidth: 196)
                                }
                            }
                        }
                        .frame(height: 28)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 11))
            .accessibilityElement(children: .contain).accessibilityLabel("待续任务，按恢复顺序排列")
        }
    }

    private var returnHint: String {
        if waiting { return "点「继续」回到上一件" }
        if tasks.first?.manual == true { return "完成后点「继续」回到上一件" }
        return "完成后自动回到上一件"
    }

    private var count: some View {
        Label("待续 \(tasks.count)", systemImage: "arrow.uturn.backward")
            .font(T.label).foregroundStyle(P.canopyDeep).fixedSize()
    }

    private func entry(_ task: TogetherSession.SuspendedTask) -> some View {
        let text = (task.app.map { $0.name + " · " } ?? "") + task.label
        return HStack(spacing: 4) {
            Text(text).font(T.callout).foregroundStyle(P.ink)
                .lineLimit(1).truncationMode(.middle).help(text)
            if compact { Spacer(minLength: 0) }
            Button { discard(task.id) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                    .foregroundStyle(P.ink2).frame(width: 24, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("不再继续：" + text)
            .accessibilityLabel("移除待续任务：" + text)
        }
        .padding(.leading, 9).padding(.trailing, 2).frame(height: 28)
        .background(P.surface, in: RoundedRectangle(cornerRadius: 7))
    }
}
