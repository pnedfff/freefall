import FreefallCore
import FreefallKit
import SwiftUI

/// Keep the desktop and the composer still as the queue grows and shrinks.
struct PracticeTrail: View {
    @ObservedObject var model: PracticeModel
    private typealias P = Theme.Palette
    private typealias T = Theme.Typography

    var body: some View {
        if !model.session.suspendedTasks.isEmpty {
            ReturnQueue(model.session, compact: false, discard: model.discardSuspended)
        } else if model.stopped {
            Label("待续任务已清空", systemImage: "square.stack.3d.up.slash")
                .font(T.body).foregroundStyle(P.ink2)
                .frame(maxWidth: .infinity, minHeight: 42)
                .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 11))
        } else {
            LookupTrail(desktop: model.desktop)
        }
    }

    private struct LookupTrail: View {
        @ObservedObject var desktop: SampleDesktop

        var body: some View {
            let finished = !desktop.marks.isEmpty
            let labels = finished ? desktop.marks : ["搜索", "明天", "项目"]
            HStack(spacing: 8) {
                Text(finished ? "完成顺序" : "任务顺序")
                    .font(T.label).foregroundStyle(P.ink2).fixedSize()
                ForEach(labels.indices, id: \.self) { index in
                    if index > 0 {
                        Image(systemName: "arrow.right").font(T.caption).foregroundStyle(P.ink2)
                    }
                    HStack(spacing: 5) {
                        if finished {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed)
                        } else {
                            Text(String(index + 1)).font(T.caption.monospacedDigit())
                                .frame(width: 19, height: 19)
                                .foregroundStyle(index == 0 ? P.canopyDeep : P.ink2)
                                .background(index == 0 ? P.canopySoft : P.surface, in: Circle())
                        }
                        Text(title(labels[index])).font(T.label).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                if labels.count == 1 { Spacer(minLength: 80) }
            }
            .padding(.horizontal, 12).frame(height: 42)
            .background(finished ? P.landed.opacity(0.09) : P.surfaceSunken, in: RoundedRectangle(cornerRadius: 11))
            .accessibilityElement(children: .combine)
        }

        private func title(_ target: String) -> String {
            switch target {
            case "搜索": return "浏览器 · 搜索"
            case "今天", "明天": return "日历 · " + target
            case "项目": return "AGY · 项目"
            default: return target
            }
        }
    }
}
