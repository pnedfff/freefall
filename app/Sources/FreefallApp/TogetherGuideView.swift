import FreefallClient
import FreefallCore
import SwiftUI

/// A short recipe at the point of use. Samples go through the same editable
/// field as the user's own words, never straight to the runner.
struct TogetherGuideView: View {
    @Binding var draft: String
    @Binding var topic: TogetherGuide
    var fieldBelow = false
    var directions: (TogetherGuide) -> String = { $0.directions }
    var focus: () -> Void
    @ViewState private var previousSample: String?

    private var canFill: Bool { draft.isEmpty || draft == previousSample }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 2) {
                ForEach(TogetherGuide.allCases, id: \.self) { item in
                    Button { topic = item } label: {
                        Text(item.rawValue).font(topic == item ? T.label : T.callout)
                            .foregroundStyle(topic == item ? P.ink : P.ink2)
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background {
                                if topic == item {
                                    RoundedRectangle(cornerRadius: Theme.Radius.segment)
                                        .fill(P.surface).shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(topic == item ? .isSelected : [])
                }
            }
            .padding(2)
            .background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("选择一个练习")
            Button {
                guard canFill else { return }
                draft = topic.command
                previousSample = draft
                focus()
            } label: {
                HStack(spacing: 8) {
                    Text(topic.command).font(T.headline).foregroundStyle(P.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 2)
                    if canFill {
                        HStack(spacing: 4) {
                            Text("填入").font(T.label)
                            Image(systemName: fieldBelow ? "arrow.down.left" : "arrow.up.left").font(T.caption)
                        }
                        .foregroundStyle(P.canopyDeep)
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(P.canopySoft, in: Capsule())
                    } else {
                        Text("已保留草稿").font(T.callout).foregroundStyle(P.ink2).fixedSize()
                    }
                }
                .frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canFill)
            .help(canFill ? "填入草稿，不执行" : "清空正在编辑的草稿后，可以填入示例")
            .accessibilityLabel("填入示例：" + topic.command)
            Text(directions(topic)).font(T.callout).foregroundStyle(P.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
