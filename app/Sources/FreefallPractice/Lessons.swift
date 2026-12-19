import FreefallCore

extension TogetherGuide {
    // Show the interaction the app is built around first.
    static let sequence: [Self] = [.stack, .revise, .tab, .locate, .carry]

    var symbol: String {
        switch self {
        case .stack: return "square.stack.3d.up"
        case .revise: return "arrow.triangle.swap"
        case .tab: return "macwindow.on.rectangle"
        case .locate: return "cursorarrow.click"
        case .carry: return "doc.on.doc"
        }
    }

    var title: String {
        switch self {
        case .stack: return "插队两次，做完自动回来"
        case .revise: return "说到一半，换个目标"
        case .tab: return "回到已经打开的网页"
        case .locate: return "先看它找得对不对"
        case .carry: return "把选中的一句话带过去"
        }
    }

    var lead: String {
        switch self {
        case .stack: return "找「搜索」时先查日历，再去 AGY 找「项目」。"
        case .revise: return "先找日历里的「今天」，再改口找「明天」。"
        case .tab: return "切到「项目看板」，再向下滚动。"
        case .locate: return "找到「搜索」后说「点它」。等你确认才会点。"
        case .carry: return "把蓝色选区带到备忘录，核对后再写入。"
        }
    }

    func clip(_ line: Int) -> String { "\(self)-\(line).aiff" }

    /// Each array is one growing transcript, not a sequence of actions.
    /// Only its last entry is final. Nothing here knows where a button is.
    var script: [[String]] {
        switch self {
        case .stack:
            return [
                ["切到", "切到浏览器", "切到浏览器，查找", command],
                ["插队", "插队，切到日历", "插队，切到日历，查找", "插队，切到日历，查找明天"],
                ["插队", "插队，切到 AGY", "插队，切到 AGY，查找", "插队，切到 AGY，查找项目"]
            ]
        case .revise:
            return [["切到", "切到日历", "切到日历，查找", command], ["不对", "不对，我说", "不对，我说的是", "不对，我说的是明天"]]
        case .tab:
            return [["打开", "打开浏览器", "打开浏览器的项目", "打开浏览器的项目看板", command], ["向下", "向下滚动"]]
        case .locate:
            return [["查找", command], ["点", "点它"]]
        case .carry:
            return [["把选中", "把选中的文字", "把选中的文字放到", command]]
        }
    }

    var takeaway: String {
        switch self {
        case .stack: return "想亲手试？填入示例，提交后选下一句，点「插队」。"
        case .revise: return "还可以说「换一个」，等它问，再答「今天」。"
        case .tab: return "记得标题里的几个字就能找，不用重新搜索。"
        case .locate: return "确认前可以取消，或换个按钮再找。"
        case .carry: return "实际使用时，先在目标应用点好输入位置。"
        }
    }
}
