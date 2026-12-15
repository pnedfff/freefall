import AppKit
import Foundation
import FreefallCore
import Testing
@testable import FreefallClient

/// Synthetic popup and window data only. Never read WeChat or the user's pasteboard.
@Suite struct WeChatPickupTests {
    func word(_ value: String, _ x: Double, _ y: Double, _ w: Double = 72) -> ChatWord {
        ChatWord(value, CGRect(x: x, y: y, width: w, height: 17))
    }
    let area = CGSize(width: 1000, height: 700)

    @Test func exactMatchesStayInsideTheContactSection() throws {
        let a = word("小周", 100, 92)
        let list = [word("小周", 62, 8), word("联系人", 18, 46), a, word("小周（同事）", 100, 142),
                    word("群聊", 22, 212), word("小周", 100, 248), word("聊天记录", 20, 301), word("小周", 100, 345)]
        #expect(try ChatLayout.result(list, name: "小周").box == a.box)
        #expect(throws: PickupIssue.ambiguous) { try ChatLayout.result(list + [word("小周", 105, 178)], name: "小周") }
        #expect(throws: PickupIssue.noMatch) { try ChatLayout.result(list, name: "周") }
        #expect(throws: PickupIssue.noMatch) { try ChatLayout.result(Array(list.dropFirst(3)), name: "小周") }
        let feature = [word("功能", 14, 23), word("文件传输助手", 54, 67), word("小周", 55, 107)]
        #expect(try ChatLayout.result(feature, name: "文件传输助手").text == "文件传输助手")
        #expect(throws: PickupIssue.noMatch) { try ChatLayout.result(feature, name: "小周") }
    }

    @Test func sidebarAndGroupsAreNotChatHeadings() {
        let other = [word("小周", 86, 23), word("小周", 386, 132), word("小周家人", 364, 26)]
        #expect(ChatLayout.header(other, name: "小周", width: 1000) == nil)
        let header = word("小周", 380, 24)
        #expect(ChatLayout.header([header], name: "小周", width: 1000)?.box == header.box)
        #expect(ChatLayout.header([header,word("（5）",458,24)], name: "小周", width: 1000) == nil)
        #expect(ChatLayout.header([word("小周(34)",360,32)], name: "小周", width: 1000) == nil)
        #expect(ChatLayout.searchBox([word("搜索",82,33),word("搜索", 540, 33)], width: 1000) != nil)
        #expect(ChatLayout.searchBox([word("搜索",82,200)], width: 1000) == nil)
    }

    @Test func favourReceivedCardsAndRejectUnrelatedText() throws {
        let header = word("小周", 364, 22)
        let words = [word("登记表.xlsx",420,190),word("5.2 KB",420,215),word("我的表.xlsx",725,300),word("6 KB",725,320),
                     word("一段文字.xlsx",418,420), word("新表.docx",420,510),word("1.4MB",419,539),
                     word("侧栏.xlsx",101,214),word("2 KB",102,230),word("省略…表.xlsx",420,362),word("2KB",421,385)]
        let found = ChatLayout.cards(words, header: header, size: area, allowOutgoing: false)
        #expect(found.map(\.name) == ["新表.docx", "登记表.xlsx"])
        #expect(ChatLayout.cards(words, header: header, size: area, allowOutgoing: true).count == 3)
        let first = try #require(found.first)
        #expect(first.stillMatches(first))
        #expect(first.matchesSize(bytes: 1_430_000))
        #expect(!first.matchesSize(bytes: 52_000))
        let card = ChatCard(name:"表.xlsx",size:"5.2 KB",box:first.box)
        #expect(card.matchesSize(bytes: 5249))
        #expect(!card.matchesSize(bytes: 7200))
        #expect(!first.stillMatches(ChatCard(name: first.name, size: first.size, box: first.box.offsetBy(dx: 0, dy: 20))))
        #expect(!first.stillMatches(ChatCard(name: first.name, size: "2KB", box: first.box)))
    }

    @Test func onlyExactAllowedMenuActionsCanRun() {
        let refused = [word("发送", 30, 24),word("转发",30,57),word("删除",30,90),word("复制链接",30,120),
                       word("打开",30,152),word("另存为",30,182)]
        #expect(ChatLayout.approvedMenuAction(in: refused, allowDownload: true) == nil)
        #expect(ChatLayout.approvedMenuAction(in: [word("复制",10,12),word("发送",10,48)], allowDownload:true) == nil)
        #expect(!ChatLayout.hasSearchControls([word("搜索",100,42), word("取消",42,76)]))
        #expect(ChatLayout.hasSearchControls([word("最近搜索",100,120)]))
        let choices = refused + [word("下载", 35, 200), word("复制",35,238)]
        #expect(ChatLayout.approvedMenuAction(in: choices, allowDownload: true)?.text == "下载")
        #expect(ChatLayout.approvedMenuAction(in: choices, allowDownload: false)?.text == "复制")
        #expect(ChatLayout.approvedMenuAction(in: choices + [word("复制", 36, 260)], allowDownload: false) == nil)
    }

    @Test @MainActor func requireNewLocalClipboardFileOfTheSelectedName() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let path = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("表格.xlsx")
        let name = path.lastPathComponent
        let count = pb.changeCount
        pb.clearContents()
        #expect(pb.writeObjects([path as NSURL]))
        #expect(try WeChatDesktop.copiedFile(after: pb.changeCount, expected: name, board: pb) == nil)
        #expect(try WeChatDesktop.copiedFile(after: count, expected: name, board: pb) == path)
        #expect(throws: PickupIssue.unavailableFile) { try WeChatDesktop.copiedFile(after: count, expected: "不同.xlsx", board: pb) }
        pb.clearContents()
        pb.setString(path.path, forType: .string)
        #expect(throws: PickupIssue.unavailableFile) { try WeChatDesktop.copiedFile(after: count, expected: name, board: pb) }
    }

    @Test func protectedWindowStopsBeforeAnyInputOrCapture() {
        let hidden = ChatWindow(pid: -1, id: 0, frame: .zero, layer: 0, protected: true)
        #expect(throws: PickupIssue.windowPrivate) { try hidden.verify() }
        #expect(throws: PickupIssue.windowPrivate) { try hidden.click(.zero) }
        #expect(ChatLayout.searchBox([word("Q 搜索", 130, 26)], width: 1200) != nil)
    }

    @Test @MainActor func explicitPasteOnlyAcceptsOneOfficeFile() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let x = root.appendingPathComponent("示例.xlsx"), d = root.appendingPathComponent("说明.docx")
        for invalid in [x.path, x.absoluteString, "https://example.invalid/示例.xlsx", "普通文字"] {
            board.clearContents()
            board.setString(invalid, forType: .string)
            #expect(throws: PickupIssue.noPaste) { try WeChatDesktop.pastedTable(from: board) }
        }
        board.clearContents()
        board.writeObjects([x as NSURL, d as NSURL])
        #expect(throws: PickupIssue.noPaste) { try WeChatDesktop.pastedTable(from: board) }
        board.clearContents()
        board.writeObjects([root.appendingPathComponent("拒绝.xlsm") as NSURL])
        #expect(throws: PickupIssue.noPaste) { try WeChatDesktop.pastedTable(from: board) }
        board.clearContents()
        board.writeObjects([x as NSURL])
        let count = board.changeCount
        #expect(try WeChatDesktop.pastedTable(from: board).lastPathComponent == "示例.xlsx")
        #expect(board.changeCount == count)
        board.clearContents()
        board.setPropertyList([d.path], forType: .init("NSFilenamesPboardType"))
        #expect(try WeChatDesktop.pastedTable(from: board).lastPathComponent == "说明.docx")
    }

    @Test func fileReadChecksExtensionSizeAndSymlinks() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chat-test-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let file = base.appendingPathComponent("验收.xlsx")
        let bytes = Data([0x50,0x4b,0x03,0x04,0x01])
        try bytes.write(to: file)
        let link = base.appendingPathComponent("链接.xlsx")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try WeChatDesktop.contents(file, expected: "验收.xlsx") == bytes)
        let wrongSize = ChatCard(name:"验收.xlsx", size:"170 KB",box:.zero)
        #expect(throws: PickupIssue.unavailableFile) { try WeChatDesktop.contents(file,expected:"验收.xlsx",card:wrongSize) }
        #expect(throws: PickupIssue.unsupported) { try WeChatDesktop.contents(link, expected: "链接.xlsx") }
        #expect(throws: PickupIssue.unavailableFile) { try WeChatDesktop.contents(file, expected: "错选.xlsx") }
        #expect(throws: PickupIssue.unavailableFile) { try WeChatDesktop.contents(URL(string:"https://example.invalid/验收.xlsx")!, expected:"验收.xlsx") }
        try Data("not a zip".utf8).write(to: file)
        #expect(throws: PickupIssue.invalidOffice) { try WeChatDesktop.contents(file, expected: "验收.xlsx") }
        try Data().write(to: file)
        #expect(throws: PickupIssue.emptyFile) { try WeChatDesktop.contents(file, expected: "验收.xlsx") }
    }

    @Test @MainActor func chineseWindowImageGoesThroughRealLocalVision() throws {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 1400,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                    bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 2000, height: 1400).fill()
        func draw(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat) {
            (text as NSString).draw(at: NSPoint(x: x * 2, y: 1400 - 2 * (y + size * 1.3)),
                                   withAttributes: [.font: NSFont.systemFont(ofSize: size * 2), .foregroundColor: NSColor.black])
        }
        draw("搜索",x: 102,y: 22,size: 15)
        draw("文件传输助手",x: 350,y: 22,size: 17)
        draw("交流会报名表.xlsx",x: 421,y: 211,size: 15)
        draw("5.2 KB",x: 421,y: 239,size: 13)
        NSGraphicsContext.restoreGraphicsState()
        let image = try #require(bitmap.cgImage)
        let window = ChatWindow(pid: 0, id: 0, frame: CGRect(origin: .zero,size: area), layer: 0)
        let top = try window.words(image, in: window.top)
        let heading = try #require(ChatLayout.header(top, name: "文件传输助手", width: area.width), "\(top.map(\.text))")
        #expect(ChatLayout.searchBox(top, width: area.width) != nil)
        let words = try window.words(image, in: CGRect(x:330,y:60,width:670,height:530))
        let cards = ChatLayout.cards(words, header: heading, size: area, allowOutgoing: true)
        #expect(cards.map(\.name) == ["交流会报名表.xlsx"], "\(words.map(\.text))")
    }
}
