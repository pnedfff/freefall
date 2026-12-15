import Foundation
import Testing
@testable import FreefallCore

@Suite struct WeChatFormTests {
    @Test func namesAreOnlyLocalSuggestions() {
        for (input, expected) in [
            ("看下微信小周发给我的文件，帮我填一下", "小周"),
            ("看下微信里陈晴昨天发来的表格", "陈晴"),
            ("微信「小李（采购）」上次发的附件", "小李（采购）"),
            ("请帮我填一下微信里文件传输助手里的表格", "文件传输助手"),
            ("微信联系人 王然 的表格帮我填一下", "王然"),
            ("张女士在微信上发给我的文件帮我填一下", "张女士"),
            ("看看微信里刚发来的表格", ""),
            ("看下微信上发给我的文件", ""),
            ("看看吴工微信里发的登记表", "吴工"),
            ("从微信选个文件填表", "")
        ] {
            #expect(WeChatForm(input)?.contact == expected, "\(input) → \(WeChatForm(input)?.contact ?? "nil")")
        }
        for command in ["查找 微信", "点击 微信", "输入 微信文件", "帮我填表", "请把微信打开", "输入 你好"] {
            #expect(WeChatForm(command) == nil)
        }
        for name in ["", " ", " a", "a\nb", "1\t2", "a/b", "朋友\u{2028}发送", String(repeating:"例", count:41)] {
            #expect(!WeChatForm.validContact(name))
        }
    }

    @Test func fileNamesCannotSelectPathsOrExecutableContent() throws {
        #expect(try #require(WeChatAttachment(name: "登记.xlsx")).isTemplate)
        #expect(try #require(WeChatAttachment(name: "申请书.DOCX")).isTemplate)
        #expect(try #require(WeChatAttachment(name: "介绍.pdf")).isTemplate == false)
        for name in ["../../x.xlsx", ".xlsx", "~$a.docx", "x.docx.app", "a.xlsm", "a.doc", "表\u{202e}exe.xlsx", "a:b.xlsx", "a.xlsx\nb.xlsx"] {
            #expect(WeChatAttachment(name: name) == nil)
        }
        #expect(WeChatAttachment(name: "表.xlsx")?.id != WeChatAttachment(name: "表.xlsx")?.id)
    }
}
