import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import FreefallClient

/// Private pasteboards only. Synthetic files are not sent to a server or to another app.
@Suite struct OfficeTransferTests {
    let header = Data([0x50,0x4b,0x03,0x04,0x01])

    @Test @MainActor func useDocumentRepresentationWhenTemporaryURLExpired() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let expired = temp.appendingPathComponent("报名 #1.xlsx")
        let item = NSPasteboardItem()
        item.setString(expired.absoluteString, forType: .fileURL)
        let type = try #require(UTType(filenameExtension: "xlsx"))
        item.setData(header, forType: .init(type.identifier))
        board.clearContents()
        #expect(board.writeObjects([item]))
        let count = board.changeCount
        let table = try WeChatDesktop.readPastedTable(from: board)
        #expect(table.name == "报名 #1.xlsx")
        #expect(table.data == header)
        #expect(board.changeCount == count)
        // A missing file, without bytes, should offer the system picker.
        board.clearContents()
        board.writeObjects([expired as NSURL])
        #expect(throws: PickupIssue.fileMissing) { try WeChatDesktop.readPastedTable(from: board) }
    }

    @Test @MainActor func acceptSingleOfficeRepresentationWithoutAPath() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let word = try #require(UTType(filenameExtension: "docx"))
        board.clearContents()
        board.setData(header, forType: .init(word.identifier))
        let table = try WeChatDesktop.readPastedTable(from: board)
        #expect(table.name.hasSuffix(".docx") && table.data == header)
        let excel = try #require(UTType(filenameExtension: "xlsx"))
        board.setData(header, forType: .init(excel.identifier))
        #expect(throws: PickupIssue.noPaste) { try WeChatDesktop.readPastedTable(from: board) }
    }

    @Test @MainActor func acceptNativeUrlsWithReservedCharacters() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = base.appendingPathComponent("测试 #2 (50%) 表格.xlsx")
        try header.write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL])
        let table = try WeChatDesktop.readPastedTable(from: board)
        #expect(table.name == file.lastPathComponent && table.data == header)
        board.clearContents()
        board.setString(file.path, forType: .string)
        #expect(throws: PickupIssue.noPaste) { try WeChatDesktop.readPastedTable(from: board) }
    }

    @Test func distinguishReadErrorsFromOfficeFormatErrors() {
        #expect(WeChatDesktop.classifyReadError(ENOENT) == .fileMissing)
        #expect(WeChatDesktop.classifyReadError(EACCES) == .fileDenied)
        #expect(WeChatDesktop.classifyReadError(EPERM) == .fileDenied)
        #expect(WeChatDesktop.classifyReadError(ELOOP) == .unsupported)
        let old = Data([0xd0,0xcf,0x11,0xe0,0xa1,0xb1,0x1a,0xe1])
        #expect(throws: PickupIssue.oldOffice) { try WeChatDesktop.validateOfficePayload(old) }
        #expect(throws: PickupIssue.tooBig) { try WeChatDesktop.validateOfficePayload(Data(count: 12*1024*1024+1)) }
        #expect(throws: PickupIssue.invalidOffice) { try WeChatDesktop.validateOfficePayload(Data("example".utf8)) }
    }
}
