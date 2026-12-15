import AppKit
import Darwin
import FreefallCore
import UniformTypeIdentifiers

/// One user-supplied Office document. An application may publish a temporary file
/// URL, the document bytes, or both. Never interpret plain clipboard text as a path.
extension WeChatDesktop {
    static let maxFileBytes = 12 * 1024 * 1024
    private static let legacyFilenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    public static func readPastedTable(from board: NSPasteboard) throws -> (data: Data, name: String) {
        let stamp = board.changeCount
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first else { throw PickupIssue.noPaste }
        let types = board.types ?? []
        let hasURL = types.contains(.fileURL) || types.contains(legacyFilenames)
        let file = try hasURL ? pastedTable(from: board) : nil
        let formats = ["xlsx", "docx"].compactMap { ext -> (String, NSPasteboard.PasteboardType)? in
            guard let kind = UTType(filenameExtension: ext) else { return nil }
            let type = NSPasteboard.PasteboardType(kind.identifier)
            return item.types.contains(type) ? (ext, type) : nil
        }
        guard formats.count <= 1 else { throw PickupIssue.noPaste }
        // A native representation belongs to the same single item, not another
        // file guessed from the pasteboard. Prefer it to an expiring file URL.
        if let (ext, type) = formats.first {
            guard file == nil || file?.pathExtension.lowercased() == ext else { throw PickupIssue.unsupported }
            if let data = item.data(forType: type), !data.isEmpty {
                guard board.changeCount == stamp else { throw PickupIssue.pasteChanged }
                try validateOfficePayload(data)
                return (data, file?.lastPathComponent ?? "粘贴的表格." + ext)
            }
        }
        guard let file else { throw PickupIssue.noPaste }
        guard board.changeCount == stamp else { throw PickupIssue.pasteChanged }
        let data = try droppedTable(file)
        guard board.changeCount == stamp else { throw PickupIssue.pasteChanged }
        return (data, file.lastPathComponent)
    }

    /// Let AppKit read the file object. Rebuilding it from .string(forType:)
    /// discards any access associated with the original URL.
    public static func pastedTable(from board: NSPasteboard) throws -> URL {
        let stamp = board.changeCount
        let types = board.types ?? []
        let file: URL
        if types.contains(.fileURL) {
            guard board.pasteboardItems?.count == 1,
                  let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  urls.count == 1, let url = urls.first, url.isFileURL else { throw PickupIssue.noPaste }
            file = url
        } else if types.contains(legacyFilenames), let names = board.propertyList(forType: legacyFilenames) as? [String],
                  names.count == 1, let path = names.first, path.hasPrefix("/") {
            file = URL(fileURLWithPath: path)
        } else {
            throw PickupIssue.noPaste
        }
        guard board.changeCount == stamp else { throw PickupIssue.pasteChanged }
        guard WeChatAttachment(name: file.lastPathComponent)?.isTemplate == true else {
            if ["xls", "doc"].contains(file.pathExtension.lowercased()) { throw PickupIssue.oldOffice }
            throw PickupIssue.noPaste
        }
        return file
    }

    /// Automatic pickup still requires a *new* file URL and the exact verified
    /// card. It may not read pre-existing data or use a fallback representation.
    static func copiedFile(after count: Int, expected: String, board: NSPasteboard = .general) throws -> URL? {
        guard board.changeCount != count else { return nil }
        guard board.types?.contains(.fileURL) == true, let url = try? pastedTable(from: board),
              url.lastPathComponent == expected else { throw PickupIssue.unavailableFile }
        return url
    }

    public static func droppedTable(_ url: URL) throws -> Data {
        try contents(url, expected: url.lastPathComponent)
    }

    static func validateOfficePayload(_ data: Data) throws {
        guard !data.isEmpty else { throw PickupIssue.emptyFile }
        guard data.count <= maxFileBytes else { throw PickupIssue.tooBig }
        if data.starts(with: [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]) { throw PickupIssue.oldOffice }
        guard data.starts(with: [0x50, 0x4b, 0x03, 0x04]) else { throw PickupIssue.invalidOffice }
    }

    static func classifyReadError(_ code: Int32) -> PickupIssue {
        switch code {
        case ENOENT, ENOTDIR, ESTALE: return .fileMissing
        case EPERM, EACCES: return .fileDenied
        case ELOOP, EISDIR: return .unsupported
        default: return .fileReading
        }
    }

    static func contents(_ url: URL, expected: String, card: ChatCard? = nil) throws -> Data {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.lastPathComponent == expected, WeChatAttachment(name: expected)?.isTemplate == true,
              url.query == nil, url.fragment == nil, !url.path.contains("\0") else {
            throw PickupIssue.unavailableFile
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Open the actual selected file; failure to obtain optional resource keys
        // alone is not proof the file is missing or unreadable.
        let fd: Int32 = try url.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw PickupIssue.fileMissing }
            let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else { throw classifyReadError(errno) }
            return descriptor
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard fstat(fd, &status) == 0 else { throw classifyReadError(errno) }
        guard (status.st_mode & S_IFMT) == S_IFREG else { throw PickupIssue.unsupported }
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw PickupIssue.nonLocal }
        guard status.st_size > 0 else { throw PickupIssue.emptyFile }
        guard status.st_size <= maxFileBytes else { throw PickupIssue.tooBig }
        if let card, !card.matchesSize(bytes: Int(status.st_size)) { throw PickupIssue.unavailableFile }
        let bytes: Data?
        do { bytes = try handle.read(upToCount: maxFileBytes + 1) }
        catch { throw PickupIssue.fileReading }
        guard let bytes, bytes.count == status.st_size else { throw PickupIssue.fileReading }
        try validateOfficePayload(bytes)
        return bytes
    }
}
