import Foundation
import FreefallCore

/// A short-lived session, owned by one form window. Search and file acquisition
/// are local; no pointer to an accessibility element ever reaches FormRequest.
public protocol WeChatPicking: AnyObject {
    func find(contact: String, currentOnly: Bool, progress: @escaping (String) -> Void) async throws -> [WeChatAttachment]
    func fetch(_ attachment: WeChatAttachment, contact: String, progress: @escaping (String) -> Void) async throws -> Data
}

public enum PickupIssue: Error, LocalizedError, Equatable {
    case windowPrivate, noPaste, accessibility, capture, unavailable, window, interrupted, search, noMatch, ambiguous, wrongChat
    case noFile, changed, notReady, unsupported, unavailableFile, tooBig
    case fileMissing, fileDenied, emptyFile, fileReading, oldOffice, invalidOffice, pasteChanged, nonLocal

    public var errorDescription: String? {
        switch self {
        case .windowPrivate: return "微信未共享主窗口，已停止自动查找。请复制表格文件或直接拖入，无需更改隐私设置。"
        case .noPaste: return "剪贴板里没有单个表格文件。请复制已下载的附件本身，或点「选择文件继续」。"
        case .accessibility: return "请在「系统设置 → 隐私与安全性 → 辅助功能」允许 Freefall，再重试。也可以直接拖入表格。"
        case .capture: return "无法识别微信窗口。请在 Freefall 设置里重新检测录屏权限，或直接拖入表格。"
        case .unavailable: return "未找到 Mac 版微信。请先安装并登录微信，或选择本机文件。"
        case .window: return "没有找到可用的微信主窗口。请先解锁微信并打开聊天列表，再重试。"
        case .interrupted: return "窗口或焦点已切换，已停止操作。请核对后重试。"
        case .search: return "无法确认微信搜索框。请打开目标会话，再点「检查当前聊天」。"
        case .noMatch: return "没找到完全匹配的联系人。请核对微信备注名，或打开对应会话后检查当前聊天。"
        case .ambiguous: return "有同名或无法区分的结果，未代选。请在微信点开正确会话，再点「检查当前聊天」。"
        case .wrongChat: return "当前聊天标题与联系人不一致，未读取附件。请核对微信显示的名称。"
        case .noFile: return "当前聊天画面里没找到收到的 Excel 或 Word 表格。请将文件卡片滚动到可见位置后检查当前聊天。"
        case .changed: return "会话或文件卡片发生变化，已停止取件。请重新查找。"
        case .notReady: return "未能取得这份附件。请确认文件已下载且未过期，或把文件卡片拖到这里。"
        case .unsupported: return "请选择 .xlsx 或 .docx 表格，不支持快捷方式、文件夹或旧版格式。"
        case .unavailableFile: return "文件名或大小与所选附件不一致，已停止自动取件。请核对后重新选择。"
        case .fileMissing: return "附件地址已失效或文件尚未下载。请在微信中下载后重新复制，或另存到“下载”再选择。"
        case .fileDenied: return "当前文件没有读取权限。点「选择文件继续」，在系统窗口中选取表格；也可先另存到“下载”。"
        case .emptyFile: return "这份文件是空的。请等微信下载完成后重新复制。"
        case .fileReading: return "文件未能完整读入。请等下载完成，或在微信中另存后选择该表格。"
        case .oldOffice: return "检测到旧版或加密的 Office 文件。请用 Excel 或 Word 另存为未加密的 .xlsx 或 .docx，不要只改后缀。"
        case .invalidOffice: return "文件内容不是可读取的 Excel 或 Word 文档。请用原应用重新导出 .xlsx 或 .docx。"
        case .pasteChanged: return "复制的内容已经变化。请重新复制一份表格，再点「粘贴表格」。"
        case .nonLocal: return "请先将文件下载到这台 Mac，再选择本机副本。"
        case .tooBig: return "文件超过 12 MB，请先另存为精简副本。"
        }
    }
}
