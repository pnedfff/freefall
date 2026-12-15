import AppKit
import FreefallClient
import FreefallCore
import SwiftUI
import UniformTypeIdentifiers

extension CodexFormView {
    @ViewBuilder var weChatIntake: some View {
        if model.automaticSearch {
            automaticIntake
        } else {
            manualIntake
        }
    }

    @ViewBuilder private var manualIntake: some View {
        HStack(alignment: .top) {
            heading("从微信取表", "右键复制已下载的附件，再点「粘贴表格」。如果微信只提供临时地址，也可直接选文件。")
            Spacer()
            Button("改用本机文件") { model.switchSource(false) }.buttonStyle(SecondaryButton())
        }
        WeChatDropZone(model: model)
        if WeChatForm(model.task) != nil {
            VStack(alignment: .leading, spacing: 5) {
                Text("你的原话 · 仅留在本机").font(T.label).foregroundStyle(P.ink2)
                Text(model.task).font(T.body).foregroundStyle(P.ink).lineLimit(2)
            }
        }
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 18)).foregroundStyle(P.landed)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text("自动查找").font(T.headline).foregroundStyle(P.ink)
                    Text("待实测").font(T.caption).foregroundStyle(P.ink2)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(P.surface))
                }
                Text("需要微信允许识别主窗口。开启窗口保护时，请用复制或拖入。")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Spacer()
            Button("查看选项") { model.setAutomaticSearch(true) }.buttonStyle(SecondaryButton())
        }
        .padding(.horizontal, 15).frame(height: 70)
        .background(RoundedRectangle(cornerRadius: 11).fill(P.surfaceSunken))
    }

    @ViewBuilder private var automaticIntake: some View {
        HStack(alignment: .top) {
            heading("自动查找 · 待实测", "仅在微信允许识别窗口时可用。只查指定会话，最多向上滚动两次；按 Esc 可停止。")
            Spacer()
            Button("返回复制或拖入") { model.setAutomaticSearch(false) }.buttonStyle(SecondaryButton())
        }
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 22)).foregroundStyle(P.landed)
                .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 11).fill(P.surface))
            VStack(alignment: .leading, spacing: 6) {
                Text("微信联系人").font(T.headline).foregroundStyle(P.ink)
                TextField("输入在微信中显示的完整名称", text: Binding(
                    get: { model.contact }, set: { model.resetLookup(); model.contact = $0 }
                )).font(.system(size: 15)).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("微信联系人").frame(maxWidth: 310)
            }
            Spacer()
            Button("检查当前聊天") { model.findFiles(currentOnly: true) }
                .buttonStyle(SecondaryButton()).disabled(!model.canFind)
                .opacity(model.canFind ? 1 : 0.5)
                .help("仅在当前聊天标题与联系人一致时查找表格，不另行搜索")
        }
        .padding(16).background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
        if model.attachments.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("你的原话 · 仅供本机取表").font(T.label).foregroundStyle(P.ink2)
                Text(model.task).font(T.body).foregroundStyle(P.ink).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack {
                Text("可见的表格 · \(model.attachments.count) 份").font(T.headline).foregroundStyle(P.ink)
                Spacer()
                Text("最近的在前").font(T.callout).foregroundStyle(P.ink2)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.attachments) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.kind == "xlsx" ? "tablecells" : "doc.text")
                                .font(.system(size: 19)).foregroundStyle(item.kind == "xlsx" ? P.landed : P.sky)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).lineLimit(1).truncationMode(.middle).font(T.headline).foregroundStyle(P.ink)
                                Text(item.detail).font(T.callout).foregroundStyle(P.ink2)
                            }
                            Spacer()
                            Button("取这份表") { model.fetchFile(item) }.buttonStyle(SecondaryButton())
                        }.padding(.horizontal, 14).frame(height: 58)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: 182)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(P.hairline))
        }
        if model.pickupIssue == .accessibility || model.pickupIssue == .capture {
            Button("打开系统设置") {
                PermissionsModel.open(model.pickupIssue == .accessibility ? "Privacy_Accessibility" : "Privacy_ScreenCapture")
            }.buttonStyle(LinkButton(color: P.canopyDeep))
        } else if model.attachments.isEmpty {
            Label("仅在本机识别微信窗口，不发送消息。单份自动取回，多份由你选。",
                  systemImage: "lock").font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WeChatDropZone: View {
    @ObservedObject var model: CodexFormModel
    @ViewState private var hovering = false
    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: "arrow.down.doc").font(.system(size: 26, weight: .medium))
                .foregroundStyle(P.canopyDeep).frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 13).fill(P.canopySoft))
            Text(hovering ? "松开以读取表格" : "也可以把附件直接拖到这里").font(T.title).foregroundStyle(P.ink)
            Text("Excel .xlsx 或 Word .docx，单个文件不超过 12 MB").font(T.callout).foregroundStyle(P.ink2)
        }
        .frame(maxWidth: .infinity).frame(height: 155)
        .background(RoundedRectangle(cornerRadius: 12).fill(hovering ? P.canopySoft : P.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(hovering ? P.canopy : P.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
        .contentShape(Rectangle())
        .onDrop(of: CodexFormModel.dropTypes, isTargeted: $hovering) { model.dropTable($0) }
    }
}
