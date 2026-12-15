import AppKit
import SwiftUI

/// A separate window keeps the selected material out of screen-control history.
struct CodexFormView: View {
    @ObservedObject var model: CodexFormModel
    var close: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            progress
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                switch model.stage {
                case .files:
                    if model.fromWeChat { weChatIntake } else { files }
                case .share: sharing
                case .review: review
                }
                Spacer(minLength: 0)
            }
            .disabled(!model.idle)
            .padding(.horizontal, 26).padding(.top, 20).padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let error = model.error {
                message(error, symbol: "exclamationmark.triangle.fill", color: P.cutaway)
            } else if let notice = model.notice {
                message(notice, symbol: "info.circle.fill", color: P.sky)
            }
            Divider()
            controls
        }
        .frame(width: 796, height: 592)
        .background(P.surface)
        .tint(P.canopy)
    }

    var progress: some View {
        HStack(spacing: 10) {
            DropMark(size: 20)
            Text("Codex 辅助填表").font(T.title).foregroundStyle(P.ink)
            Text("试用").font(T.caption).foregroundStyle(P.canopyDeep)
                .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(P.canopySoft))
            Spacer()
            ForEach(CodexFormModel.Stage.allCases, id: \.rawValue) { stage in
                let index = stage.rawValue
                let active = model.stage.rawValue == index
                let past = index < model.stage.rawValue
                if index > 0 { Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(P.ink3) }
                HStack(spacing: 6) {
                    Group {
                        if past { Image(systemName: "checkmark") }
                        else { Text("\(index + 1)") }
                    }
                    .font(T.caption).foregroundStyle(active ? .white : past ? P.landed : P.ink2)
                    .frame(width: 21, height: 21).background(Circle().fill(active ? P.canopy : P.surfaceSunken))
                    Text([model.fromWeChat || model.pickedFromChat ? "微信取表" : "选择文件", "确认分享", "核对草稿"][index])
                        .font(active ? T.label : T.callout).foregroundStyle(active ? P.ink : P.ink2)
                }
            }
        }
        .padding(.horizontal, 26).frame(height: 62)
    }

    func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 22, weight: .semibold)).foregroundStyle(P.ink)
            Text(detail).font(T.body).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    func message(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(.horizontal, 26).padding(.bottom, 12)
    }

    @ViewBuilder var files: some View {
        HStack(alignment: .top) {
            heading("选择要填写的表格", "选择本机文件，或从微信取回联系人发来的表格。")
            Spacer()
            Button("从微信取表") { model.switchSource(true) }.buttonStyle(SecondaryButton())
        }
        VStack(alignment: .leading, spacing: 7) {
            Text("任务说明 · 可修改").font(T.headline).foregroundStyle(P.ink)
            input($model.task, hint: "例如：请按报名资料填好这张表，没写明的内容留空。", height: 64)
        }
        VStack(spacing: 0) {
            fileRow(template: true)
            Divider().padding(.leading, 60)
            fileRow(template: false)
        }
        .padding(.horizontal, 14)
        .background(RoundedRectangle(cornerRadius: 12).fill(P.surfaceSunken))
        HStack(spacing: 6) {
            Image(systemName: "lock").foregroundStyle(P.ink2)
            Text("文件先在本机读取。单个文件不超过 12 MB。").font(T.callout).foregroundStyle(P.ink2)
            Spacer()
            if model.template == nil && model.notes.isEmpty {
                Button("试用虚构示例") { model.loadExample() }.buttonStyle(LinkButton(color: P.canopyDeep))
            }
        }
    }

    func fileRow(template: Bool) -> some View {
        let name = template ? model.templateName : model.referenceName
        let title = template ? "待填表格" : "参考资料（可选）"
        let detail = template ? "Excel .xlsx 或 Word .docx 表格" : "Excel、Word、文字版 PDF、TXT、CSV、MD；也可在下一步粘贴"
        return HStack(spacing: 14) {
            Image(systemName: template ? "tablecells" : "doc.text")
                .font(.system(size: 20)).foregroundStyle(template ? P.canopyDeep : P.ink2)
                .frame(width: 42, height: 42).background(RoundedRectangle(cornerRadius: 9).fill(P.surface))
            VStack(alignment: .leading, spacing: 4) {
                Text(name.isEmpty ? title : name).font(T.headline).foregroundStyle(P.ink)
                    .lineLimit(1).truncationMode(.middle)
                Text(name.isEmpty ? detail : (template ? "识别到 \(model.fields.count) 个候选空格" : "已提取 \(model.notes.count) 字，下一步可以删改"))
                    .font(T.callout).foregroundStyle(P.ink2).lineLimit(2)
            }
            Spacer()
            if !name.isEmpty && !template {
                Button("移除") { model.setReference("", name: "") }.buttonStyle(LinkButton())
            }
            Button(name.isEmpty ? (template ? "选择表格…" : "添加资料…") : "更换…") {
                model.choose(template: template)
            }.buttonStyle(SecondaryButton())
        }
        .frame(height: 82)
    }

    func input(_ text: Binding<String>, hint: String, height: CGFloat) -> some View {
        TextEditor(text: text).font(T.body).foregroundStyle(P.ink)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 6).padding(.vertical, 7)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 8).fill(P.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(P.hairlineStrong))
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(hint).font(T.body).foregroundStyle(P.ink3).padding(.horizontal, 12).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(hint)
    }

    @ViewBuilder var sharing: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 16) {
                Text("核对要交给 Codex 的内容").font(.system(size: 22, weight: .semibold)).foregroundStyle(P.ink)
                Spacer()
                Text(model.templateName).font(T.callout).foregroundStyle(P.ink2).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 320, alignment: .trailing).help(model.templateName)
            }
            Text("只发送勾选的字段名、右侧填写要求和资料摘录。不会附上原文件、文件名、微信画面或聊天记录。")
                .font(T.body).foregroundStyle(P.ink2)
        }
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("字段名  \(model.picked.count)/\(model.fields.count)").font(T.headline)
                    Spacer()
                    Button(model.selected.count == model.fields.count ? "取消全选" : "全选") {
                        model.selected = model.selected.count == model.fields.count ? [] : Set(model.fields.map(\.id))
                    }.buttonStyle(LinkButton(color: P.canopyDeep))
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.fields) { field in
                            Toggle(isOn: Binding(get: { model.selected.contains(field.id) }, set: { on in
                                if on { model.selected.insert(field.id) } else { model.selected.remove(field.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(field.label).font(T.body).foregroundStyle(P.ink).fixedSize(horizontal: false, vertical: true)
                                    Text(field.location).font(T.caption).foregroundStyle(P.ink2).lineLimit(1)
                                }.padding(.vertical, 9)
                            }
                            .toggleStyle(.checkbox)
                            Divider()
                        }
                    }.padding(.horizontal, 12)
                }
                .frame(height: 286).background(RoundedRectangle(cornerRadius: 9).fill(P.surfaceSunken))
            }
            .frame(width: 247)
            VStack(alignment: .leading, spacing: 8) {
                labelCounter("填写要求", text: model.shareTask, limit: 2000)
                input($model.shareTask, hint: "说明要填什么", height: 70)
                HStack(spacing: 10) {
                    Text("资料摘录").font(T.headline)
                    Button(model.referenceName.isEmpty ? "添加资料…" : "更换资料…") { model.choose(template: false) }
                        .buttonStyle(LinkButton(color: P.canopyDeep))
                    if !model.referenceName.isEmpty {
                        Button("移除") { model.setReference("", name: "") }.buttonStyle(LinkButton())
                    }
                    Spacer()
                    Text("\(model.notes.unicodeScalars.count) / 24,000").font(T.caption.monospacedDigit())
                        .foregroundStyle(model.notes.unicodeScalars.count > 24000 ? P.cutaway : P.ink2)
                }.padding(.top, 5)
                input($model.notes, hint: "例如：单位名称、联系人、所在城市。没有明确依据的值将留空。", height: 177)
                    .onChange(of: model.needsFacts) { _, missing in if !missing { model.notice = nil } }
            }
        }
        .foregroundStyle(P.ink)
    }

    func labelCounter(_ label: String, text: String, limit: Int) -> some View {
        HStack {
            Text(label).font(T.headline)
            Spacer()
            Text("\(text.unicodeScalars.count) / \(limit)").font(T.caption.monospacedDigit())
                .foregroundStyle(text.unicodeScalars.count > limit ? P.cutaway : P.ink2)
        }
    }

    @ViewBuilder var review: some View {
        if let saved = model.saved {
            VStack(spacing: 14) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 42)).foregroundStyle(P.landed)
                Text("副本已保存").font(.system(size: 22, weight: .semibold))
                Text(saved.lastPathComponent).font(T.body).foregroundStyle(P.ink2).lineLimit(2)
                Text("写入了 \(model.writable.count) 个字段。原件未修改，副本未发送。")
                    .font(T.body).foregroundStyle(P.ink2)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                    .buttonStyle(SecondaryButton())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            heading("核对每一项，再另存副本", "只写入勾选的内容。未找到依据或来源冲突的字段保持空白，你可以手动补充后勾选。")
            HStack(spacing: 12) {
                Text("写入字段").frame(width: 175, alignment: .leading)
                Text("建议值 · 可修改").frame(width: 218, alignment: .leading)
                Text("原文依据")
                Spacer()
            }.font(T.label).foregroundStyle(P.ink2).padding(.horizontal, 12)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach($model.lines) { $line in
                        FormLineView(line: $line)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(P.hairline))
        }
    }

    var controls: some View {
        HStack(spacing: 12) {
            if let status = model.busy {
                ProgressView().controlSize(.small)
                Text(status).font(T.body).foregroundStyle(P.ink2)
                Spacer()
                Button("停止") { model.cancel() }.buttonStyle(SecondaryButton()).keyboardShortcut(.cancelAction)
            } else if model.saved != nil {
                Spacer()
                Button("完成", action: close).buttonStyle(PrimaryButton())
            } else {
                switch model.stage {
                case .files where model.fromWeChat && !model.automaticSearch:
                    Label("只读取你粘贴或拖入的一份表格，不读取聊天记录。", systemImage: "lock")
                        .font(T.callout).foregroundStyle(P.ink2)
                    Spacer()
                    Button("取消", action: close).buttonStyle(SecondaryButton())
                    if model.error != nil {
                        Button("重新粘贴", action: model.pasteTable).buttonStyle(SecondaryButton())
                            .keyboardShortcut("v", modifiers: .command)
                        Button("选择文件继续…") { model.choose(template: true) }.buttonStyle(PrimaryButton())
                    } else {
                        Button("粘贴表格", action: model.pasteTable).buttonStyle(PrimaryButton())
                            .keyboardShortcut("v", modifiers: .command).help("粘贴复制的 Excel 或 Word 文件（⌘V）")
                    }
                case .files where model.fromWeChat:
                    Text("取件会用微信「复制」替换剪贴板，确认分享前不调用 Codex。").font(T.callout).foregroundStyle(P.ink2)
                    Spacer()
                    Button("取消", action: close).buttonStyle(SecondaryButton())
                    primary(model.attachments.isEmpty ? "打开微信并取表" : "重新查找", enabled: model.canFind) { model.findFiles() }
                case .files:
                    Text(model.task.unicodeScalars.count > 2000 ? "原话最多 2000 字，请精简。" : "先核对，确认后才发送。")
                        .font(T.callout).foregroundStyle(P.ink2)
                    Spacer()
                    Button("取消", action: close).buttonStyle(SecondaryButton())
                    primary("核对分享内容", enabled: model.validTask && model.template != nil) { model.go(.share) }
                case .share:
                    Button("上一步") { model.go(.files) }.buttonStyle(SecondaryButton())
                    Spacer()
                    Text(model.needsFacts ? "请先补充填写资料" : "使用订阅额度 · 云端处理").font(T.callout).foregroundStyle(P.ink2)
                    primary("确认并交给 Codex", enabled: model.canShare, action: model.generate)
                case .review:
                    Button("返回核对") { model.go(.share) }.buttonStyle(SecondaryButton())
                    Spacer()
                    Text("已选 \(model.writable.count) / \(model.lines.count) 项").font(T.callout).foregroundStyle(P.ink2)
                    primary("另存副本…", enabled: model.canExport, action: model.chooseSaveLocation)
                }
            }
        }
        .frame(height: 66).padding(.horizontal, 26)
    }

    func primary(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(PrimaryButton()).disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }
}

private struct FormLineView: View {
    @Binding var line: FormLine
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Toggle(isOn: $line.included) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.field.label).font(T.headline).lineLimit(2).foregroundStyle(P.ink)
                    Text(line.field.location).font(T.caption).foregroundStyle(P.ink2).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox).disabled(!line.valid && !line.included)
            .frame(width: 175, alignment: .leading)
            TextField("手动补充后勾选", text: $line.value).textFieldStyle(.roundedBorder)
                .frame(width: 218).accessibilityLabel(line.field.label)
            VStack(alignment: .leading, spacing: 4) {
                Text(line.badge).font(T.caption).foregroundStyle(line.changed ? P.ink2 : line.match.status == "supported" ? P.landed : P.holdDeep)
                Text(line.changed ? "请核对手动修改的内容。" : line.match.evidence.isEmpty ? "没有可直接填写的原文。" : line.match.evidence)
                    .font(T.callout).foregroundStyle(P.ink2).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
    }
}
