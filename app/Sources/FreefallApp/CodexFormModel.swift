import AppKit
import Combine
import Foundation
import FreefallClient
import FreefallCore
import PDFKit
import UniformTypeIdentifiers

struct FormField: Codable, Identifiable, Equatable {
    let id: String
    let label: String
    let location: String
}

/// Only these two properties of a selected field can enter a sharing request.
struct FormLabel: Encodable {
    let id: String
    let label: String
}

struct FormMatch: Codable {
    let id: String
    let value: String
    let evidence: String
    let status: String
}

struct FormLine: Identifiable {
    var id: String { field.id }
    let field: FormField
    let match: FormMatch
    var value: String
    var included: Bool
    var changed: Bool { value != match.value }
    var valid: Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.unicodeScalars.count <= 1000 &&
            value.rangeOfCharacter(from: .controlCharacters) == nil
    }
    var badge: String {
        if changed { return valid ? "已手改" : "待补充" }
        switch match.status {
        case "supported": return "有依据"
        case "conflict": return "有冲突"
        case "unverified": return "待核实"
        default: return "待补充"
        }
    }
}

struct FormReply: Decodable {
    let ok: Bool
    var error: String?
    var file: Data?
    var fields: [FormField]?
    var task: String?
    var notes: String?
    var shortened: Bool?
    var rows: [FormMatch]?
}

/// File parsing and saving never run the model. Generation cannot include a path or attachment.
struct FormRequest: Encodable {
    let action: String
    var kind: String?
    var file: Data?
    var task: String?
    var notes: String?
    var fields: [FormLabel]?
    var consent: Bool?
    var values: [String: String]?
}

final class FormWorker {
    let python: URL
    private var process: Process?

    init(python: URL? = nil) {
        #if FREEFALL_BUNDLED
        // Never fall back to a developer checkout in the distributed application.
        self.python = python ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Runtime/bin/python3.13")
        #else
        let root = BrainLaunch.rootNextTo(bundlePath: Bundle.main.bundlePath)
        let nearby = root + "/.venv/bin/python"
        let local = FileManager.default.isExecutableFile(atPath: nearby) ? nearby : BrainProcess.readInstall()?.python
        self.python = python ?? URL(fileURLWithPath: local ?? nearby)
        #endif
    }

    func cancel() {
        let current = process
        process = nil
        if let current, current.isRunning { current.terminate() }
    }

    func run(_ request: FormRequest, done: @escaping (FormReply) -> Void) {
        guard process == nil else { return }
        let child = Process()
        let input = Pipe(), output = Pipe()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folder = home.appendingPathComponent("work/freefall/codex-form-runtime", isDirectory: true)
        child.executableURL = python
        child.arguments = ["-I", "-B", "-m", "freefall.form_draft"]
        child.currentDirectoryURL = folder
        child.environment = ["HOME": home.path, "LANG": "en_US.UTF-8", "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                             "TMPDIR": folder.path]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try child.run()
        } catch {
            #if FREEFALL_BUNDLED
            done(FormReply(ok: false, error: "无法启动本机填表组件，请重新安装完整的 Freefall.app。"))
            #else
            done(FormReply(ok: false, error: "请在 Freefall 源码目录运行 make app，安装本机填表组件。"))
            #endif
            return
        }
        process = child
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sink = input.fileHandleForWriting
            _ = fcntl(sink.fileDescriptor, F_SETNOSIGPIPE, 1)
            let result: FormReply
            do {
                try sink.write(contentsOf: JSONEncoder().encode(request))
                try sink.close()
                let reply = try output.fileHandleForReading.readToEnd() ?? Data()
                child.waitUntilExit()
                result = try JSONDecoder().decode(FormReply.self, from: reply)
            } catch {
                try? sink.close()
                if child.isRunning { child.terminate() }
                result = FormReply(ok: false, error: "没有收到完整的处理结果，请重试。")
            }
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.process = nil
                done(result)
            }
        }
    }
}

/// Window-scoped state. Nothing here is written to screen history or UserDefaults.
final class CodexFormModel: ObservableObject {
    enum Stage: Int, CaseIterable { case files, share, review }
    @Published var stage: Stage = .files
    @Published var task: String
    @Published var fromWeChat: Bool
    @Published private(set) var automaticSearch = false
    var pasteboard: () -> NSPasteboard = { .general }
    @Published var contact: String
    @Published private(set) var attachments: [WeChatAttachment] = []
    @Published private(set) var pickupIssue: PickupIssue?
    @Published private(set) var pickedFromChat = false
    @Published var shareEdit: String?
    private var pickup: WeChatPicking?
    private var pickupJob: Task<Void, Never>?
    private var pickupID: UUID?
    private var inputMonitor: Any?
    private let makePickup: () -> WeChatPicking
    var revealForm: () -> Void = {}
    @Published var notes = ""
    @Published var templateName = ""
    @Published var referenceName = ""
    @Published var fields: [FormField] = []
    @Published var selected: Set<String> = []
    @Published var lines: [FormLine] = []
    @Published var busy: String?
    @Published var error: String?
    @Published var notice: String?
    @Published var saved: URL?
    private(set) var template: Data?
    private(set) var kind = ""
    private var exampleOriginal: String?
    private let worker: FormWorker
    var available: () -> Bool = { true }

    init(task: String, worker: FormWorker = FormWorker(), makePickup: @escaping () -> WeChatPicking = { WeChatDesktop() }) {
        let intent = WeChatForm(task)
        self.task = task.isEmpty ? "请根据参考资料填写表格，没有明确依据的字段留空。" : task
        self.contact = intent?.contact ?? ""
        self.fromWeChat = intent != nil
        self.makePickup = makePickup
        self.worker = worker
    }

    var privateLookup: Bool { pickedFromChat || WeChatForm(task) != nil }
    var shareTask: String {
        get { privateLookup ? (shareEdit ?? WeChatForm.shareInstruction) : task }
        set { if privateLookup { shareEdit = newValue } else { task = newValue } }
    }
    var needsFacts: Bool {
        privateLookup && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            shareTask.trimmingCharacters(in: .whitespacesAndNewlines) == WeChatForm.shareInstruction
    }
    var recipient: String { contact.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canFind: Bool { idle && stage == .files && fromWeChat && automaticSearch && WeChatForm.validContact(recipient) }

    var idle: Bool { busy == nil }
    var validTask: Bool { !task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && task.unicodeScalars.count <= 2000 }
    var picked: [FormField] { fields.filter { selected.contains($0.id) } }
    var writable: [FormLine] { lines.filter { $0.included && $0.valid } }
    var canShare: Bool { idle && !needsFacts && template != nil && !picked.isEmpty && notes.unicodeScalars.count <= 24000 &&
        !shareTask.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && shareTask.unicodeScalars.count <= 2000 }
    var canExport: Bool { idle && !writable.isEmpty && !lines.contains { $0.included && !$0.valid } }

    func cancel() {
        endInputMonitor()
        pickupID = nil
        pickupJob?.cancel()
        pickupJob = nil
        worker.cancel()
        busy = nil
    }

    func clear() {
        cancel()
        resetLookup()
        contact = ""
        automaticSearch = false
        pickedFromChat = false
        shareEdit = nil
        template = nil
        fields = []
        exampleOriginal = nil
        templateName = ""
        referenceName = ""
        selected = []
        task = ""
        notes = ""
        lines = []
        saved = nil
    }

    func resetLookup() {
        attachments = []
        pickup = nil
        pickupIssue = nil
        error = nil
        notice = nil
    }

    func switchSource(_ chat: Bool) {
        guard idle, stage == .files else { return }
        resetLookup()
        fromWeChat = chat
        automaticSearch = false
        if chat && contact.isEmpty { contact = WeChatForm(task)?.contact ?? "" }
    }

    func setAutomaticSearch(_ enabled: Bool) {
        guard idle, stage == .files, fromWeChat else { return }
        resetLookup()
        automaticSearch = enabled
    }

    func pasteTable() {
        guard idle, stage == .files, fromWeChat, !automaticSearch else { return }
        resetLookup()
        do {
            let table = try WeChatDesktop.readPastedTable(from: pasteboard())
            load(table.data, name: table.name, asTemplate: true, chat: true)
        } catch {
            let issue = (error as? PickupIssue) ?? .fileReading
            self.pickupIssue = issue
            self.error = issue.errorDescription
        }
    }

    /// The two buttons that call this explicitly authorize a native WeChat lookup.
    /// The text recognizer can suggest a name but cannot trigger any app interaction.
    func findFiles(currentOnly: Bool = false) {
        guard canFind else { return }
        guard available() else { error = "请先结束识屏任务或实时模式。"; return }
        resetLookup()
        let session = makePickup()
        pickup = session
        runPickup(using: session, currentOnly: currentOnly, choice: nil)
    }

    func fetchFile(_ file: WeChatAttachment) {
        guard canFind, let pickup, file.isTemplate, attachments.contains(file) else { return }
        guard available() else { error = "请先结束识屏任务或实时模式。"; return }
        runPickup(using: pickup, currentOnly: true, choice: file)
    }

    private func endInputMonitor() {
        if let monitor = inputMonitor { NSEvent.removeMonitor(monitor); inputMonitor = nil }
    }

    private func runPickup(using session: WeChatPicking, currentOnly: Bool, choice: WeChatAttachment?) {
        let name = recipient
        let id = UUID()
        pickupID = id
        error = nil
        notice = nil
        pickupIssue = nil
        busy = choice == nil ? "正在定位微信窗口…" : "正在重新核对会话和附件…"
        if session is WeChatDesktop && AXPermission.trusted {
            // Stop on user takeover while the WeChat window has focus. Do not
            // read key codes or text. Our own process-targeted events are tagged.
            inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                guard let self, self.pickupID == id,
                      event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Freefall.eventTag else { return }
                self.cancel()
                self.resetLookup()
                self.error = PickupIssue.interrupted.errorDescription
            }
        }
        pickupJob = Task { @MainActor [weak self] in
            let progress: (String) -> Void = { [weak self] status in
                DispatchQueue.main.async {
                    if self?.pickupID == id { self?.busy = status }
                }
            }
            do {
                let target: WeChatAttachment
                if let choice { target = choice }
                else {
                    let found = try await session.find(contact: name, currentOnly: currentOnly, progress: progress)
                        .filter(\.isTemplate)
                    try Task.checkCancellation()
                    guard let self, self.pickupID == id, self.recipient == name else { throw PickupIssue.interrupted }
                    guard !found.isEmpty else { throw PickupIssue.noFile }
                    self.attachments = found
                    guard found.count == 1 else {
                        self.finishPickup()
                        return
                    }
                    target = found[0]
                }
                try Task.checkCancellation()
                let data = try await session.fetch(target, contact: name, progress: progress)
                try Task.checkCancellation()
                guard let self, self.pickupID == id, self.recipient == name, self.available() else { throw PickupIssue.interrupted }
                self.finishPickup()
                self.load(data, name: target.name, asTemplate: true, chat: true)
            } catch {
                guard let self, self.pickupID == id else { return }
                let issue = (error as? PickupIssue) ?? .interrupted
                self.resetLookup()
                if issue == .windowPrivate { self.automaticSearch = false }
                self.pickupIssue = issue
                self.error = issue.errorDescription
                self.finishPickup(reveal: issue != .interrupted)
            }
        }
    }

    private func finishPickup(reveal: Bool = true) {
        endInputMonitor()
        pickupID = nil
        pickupJob = nil
        busy = nil
        if reveal { revealForm() }
    }

    private func run(_ request: FormRequest, _ progress: String, complete: @escaping (CodexFormModel, FormReply) -> Void) {
        guard idle else { return }
        error = nil
        notice = nil
        busy = progress
        worker.run(request) { [weak self] reply in
            guard let self else { return }
            self.busy = nil
            guard reply.ok else { self.error = reply.error ?? "未完成，请重试。"; return }
            complete(self, reply)
        }
    }

    private func setTemplate(_ file: Data, _ fields: [FormField], name: String, kind: String) {
        self.template = file
        self.templateName = name
        self.shareEdit = nil
        self.pickedFromChat = false
        self.fromWeChat = false
        self.automaticSearch = false
        self.resetLookup()
        self.kind = kind
        self.fields = fields
        self.selected = Set(fields.map(\.id))
        lines = []
        saved = nil
    }

    func loadExample() {
        guard stage == .files, idle else { return }
        run(FormRequest(action: "example"), "正在准备本机示例…") { model, reply in
            guard let data = reply.file, let fields = reply.fields, let task = reply.task, let notes = reply.notes else { return }
            model.setTemplate(data, fields, name: "交流会报名表（示例）.xlsx", kind: "xlsx")
            model.exampleOriginal = model.task
            model.task = task
            model.notes = notes
            model.referenceName = "虚构报名资料"
            model.notice = "已载入虚构示例。只有下一步确认后才会使用订阅。"
        }
    }

    static let officeTypes = ["xlsx", "docx"].compactMap { UTType(filenameExtension: $0) }
    static let dropTypes = [UTType.fileURL] + officeTypes

    func dropTable(_ items: [NSItemProvider]) -> Bool {
        guard idle, fromWeChat, !automaticSearch, stage == .files else { return false }
        resetLookup()
        guard items.count == 1, let item = items.first,
              let type = Self.dropTypes.first(where: { item.hasItemConformingToTypeIdentifier($0.identifier) }) else {
            error = "请一次拖入一份 Excel 或 Word 表格。"
            return false
        }
        let id = UUID()
        pickupID = id
        busy = "正在接收拖入的表格…"
        // File representations can be temporary. Read the bounded local file
        // inside the provider callback; never retain a provider's URL for later.
        let receive: (URL?) -> Void = { [weak self] url in
            let reply = Result<(Data, String), Error> {
                guard let url, WeChatAttachment(name: url.lastPathComponent)?.isTemplate == true,
                      type == .fileURL || type.preferredFilenameExtension == url.pathExtension.lowercased()
                else { throw PickupIssue.unsupported }
                return (try WeChatDesktop.droppedTable(url), url.lastPathComponent)
            }
            DispatchQueue.main.async {
                guard let self, self.pickupID == id else { return }
                self.pickupID = nil
                self.busy = nil
                switch reply {
                case .success(let (data, name)): self.load(data, name: name, asTemplate: true, chat: true)
                case .failure(let problem): self.error = ((problem as? PickupIssue) ?? .fileReading).errorDescription
                }
            }
        }
        if type == .fileURL {
            item.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                receive(data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
            }
        } else {
            item.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in receive(url) }
        }
        return true
    }

    func choose(template isTemplate: Bool) {
        guard (stage == .files || (stage == .share && !isTemplate)), idle else { return }
        let panel = NSOpenPanel()
        panel.title = isTemplate ? "选择待填表格" : "选择参考资料"
        if isTemplate && fromWeChat && error != nil {
            panel.title = "选择已下载的 Excel 或 Word 表格"
            panel.prompt = "读取表格"
            panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        }
        let types = isTemplate ? ["xlsx", "docx"] : ["xlsx", "docx", "txt", "md", "csv", "pdf"]
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Use the fresh system selection, never retry a stale pasteboard URL.
        load(url, asTemplate: isTemplate)
    }

    func load(_ url: URL, asTemplate: Bool) {
        guard (stage == .files || (stage == .share && !asTemplate)), idle else { return }
        error = nil
        notice = nil
        if fromWeChat && asTemplate {
            do {
                let data = try WeChatDesktop.droppedTable(url)
                load(data, name: url.lastPathComponent, asTemplate: true, chat: true)
            } catch { self.error = ((error as? PickupIssue) ?? .fileReading).errorDescription }
            return
        }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 12 * 1024 * 1024,
              let data = try? Data(contentsOf: url), !data.isEmpty else {
            error = "无法读取，请检查文件是否已下载、非空且不超过 12 MB。"
            return
        }
        load(data, name: url.lastPathComponent, asTemplate: asTemplate, chat: false)
    }

    func load(_ data: Data, name: String, asTemplate: Bool, chat: Bool) {
        guard (stage == .files || (stage == .share && !asTemplate)), idle else { return }
        guard !data.isEmpty else { error = PickupIssue.emptyFile.errorDescription; return }
        guard data.count <= 12 * 1024 * 1024 else { error = PickupIssue.tooBig.errorDescription; return }
        let kind = (name as NSString).pathExtension.lowercased()
        if asTemplate {
            guard ["xlsx", "docx"].contains(kind) else { error = PickupIssue.unsupported.errorDescription; return }
            run(FormRequest(action: "inspect", kind: kind, file: data), "正在本机识别表格空格…") { model, reply in
                guard let fields = reply.fields else { return }
                if let original = model.exampleOriginal {
                    model.task = original
                    if model.referenceName == "虚构报名资料" { model.setReference("", name: "") }
                    model.exampleOriginal = nil
                }
                model.setTemplate(data, fields, name: name, kind: kind)
                model.pickedFromChat = chat
                if chat {
                    model.go(.share)
                    model.notice = model.needsFacts ? "已识别表格。请在右侧添加资料、粘贴内容或写明要填的信息。" : nil
                }
            }
        } else if kind == "pdf" {
            guard let document = PDFDocument(data: data), !document.isLocked else {
                error = "PDF 受保护或无法打开，请粘贴需要的资料。"
                return
            }
            var text = ""
            for index in 0..<min(document.pageCount, 120) where text.count <= 24000 {
                if let line = document.page(at: index)?.string { text += line + "\n" }
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error = "这份 PDF 没有可提取的文字。请在下一步粘贴资料。"
                return
            }
            setReference(String(text.prefix(24000)), name: name,
                         shortened: text.count > 24000 || document.pageCount > 120)
        } else {
            run(FormRequest(action: "material", kind: kind, file: data), "正在本机提取文字…") { model, reply in
                guard let notes = reply.notes else { return }
                model.setReference(notes, name: name, shortened: reply.shortened ?? false)
            }
        }
    }

    func setReference(_ text: String, name: String, shortened: Bool = false) {
        notes = text
        referenceName = name
        notice = shortened ? "资料较长，只提取了前面的部分，请在下一步核对。" : nil
    }

    func go(_ next: Stage) {
        guard idle else { return }
        error = nil
        notice = nil
        stage = next
    }

    /// Called only by the explicit confirmation button on the sharing page.
    func generate() {
        guard stage == .share, canShare else { return }
        guard available() else { error = "请先结束正在运行的识屏任务或实时模式。"; return }
        let approved = picked
        let labels = approved.map { FormLabel(id: $0.id, label: $0.label) }
        let request = FormRequest(action: "generate", task: shareTask, notes: notes, fields: labels, consent: true)
        run(request, "Codex 正在核对资料并生成草稿…") { model, reply in
            guard let rows = reply.rows, rows.map(\.id) == approved.map(\.id) else {
                model.error = "字段没有对齐，请重新核对。"
                return
            }
            model.lines = zip(approved, rows).map { field, row in
                FormLine(field: field, match: row, value: row.value, included: row.status == "supported" && !row.value.isEmpty)
            }
            model.saved = nil
            model.stage = .review
        }
    }

    func chooseSaveLocation() {
        guard stage == .review, canExport else { return }
        let panel = NSSavePanel()
        panel.title = "另存填表副本"
        panel.nameFieldStringValue = (templateName as NSString).deletingPathExtension + "-草稿." + kind
        if let type = UTType(filenameExtension: kind) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saveCopy(to: url)
    }

    func saveCopy(to url: URL) {
        guard stage == .review, canExport, let template else { return }
        guard url.pathExtension.lowercased() == kind, !FileManager.default.fileExists(atPath: url.path) else {
            error = "请另取一个新文件名，试用版不会覆盖已有文件。"
            return
        }
        let values = Dictionary(uniqueKeysWithValues: writable.map { ($0.id, $0.value) })
        run(FormRequest(action: "export", kind: kind, file: template, values: values), "正在本机生成副本…") { model, reply in
            do {
                guard let result = reply.file else { throw CocoaError(.fileWriteUnknown) }
                try result.write(to: url, options: .withoutOverwriting)
                model.saved = url
            } catch { model.error = "副本未保存，请检查文件名和保存位置。原件没有修改。" }
        }
    }
}
