import AppKit
import ApplicationServices
import FreefallCore

extension TogetherMac {
    /// A user-requested reading of just this foreground document. No clipboard,
    /// cookies, browser scripts, hidden tab list or system-wide AX tree.
    public func voicePage(_ app: TogetherApp, at location: TogetherLocation,
                          whileCurrent: () -> Bool) -> (text: String?, reason: String?) {
        let moved: (String?, String?) = (nil, "当前窗口已变化，请在想读的页面上再说一次。")
        guard whileCurrent(), AXPermission.trusted, taskLocation(in: app) == location,
              let window = frontWindow(app), window.sharingReported, !window.protected else { return moved }
        let root = AXNode.application(pid: app.pid)
        AXUIElementSetMessagingTimeout(root.element, 0.25)
        guard let node = root.node(kAXFocusedWindowAttribute) ?? root.node(kAXMainWindowAttribute),
              node.pid == app.pid, Self.matches(node.frame, window) else { return moved }
        if root.focused?.isSecure == true { return (nil, "密码区域不会被读取。") }
        let words = Self.visibleText(node, clip: window.frame, expectWeb: TogetherApps.isBrowser(app),
                                     whileCurrent: whileCurrent)
        guard whileCurrent(), frontWindow(app) == window, taskLocation(in: app) == location else { return moved }
        if words.count >= 48 { return (words, nil) }
        // No text layer (such as a scanned document). OCR remains scoped to
        // the verified window and is never used to bypass a protected window.
        if CGPreflightScreenCaptureAccess(), whileCurrent(), let items = Self.read(window), whileCurrent(),
           frontWindow(app) == window, taskLocation(in: app) == location {
            let ocr = items.prefix(350).map(\.text).joined(separator: "\n")
            if ocr.count > words.count { return (String(ocr.prefix(12000)), nil) }
        }
        if !words.isEmpty { return (words, nil) }
        return (nil, "这里没读到正文。请选中要处理的文字，或核对屏幕录制权限。")
    }

    private static func visibleText(_ window: AXNode, clip: CGRect, expectWeb: Bool, whileCurrent: () -> Bool) -> String {
        var stack: [(AXNode, Bool)] = [(window, false)]
        var result = [String](), length = 0, count = 0
        let ignored: Set<String> = ["AXMenu", "AXMenuBar", "AXToolbar", "AXTabGroup", "AXSheet", "AXTextField",
                                    "AXComboBox", "AXSecureTextField", "AXButton", "AXRadioButton", "AXScrollBar"]
        let start = ProcessInfo.processInfo.systemUptime
        while let (node, web) = stack.popLast(), count < 1350, length < 12000,
              ProcessInfo.processInfo.systemUptime - start < 1.4 {
            count += 1
            guard whileCurrent() else { return "" }
            let role = node.role
            if ignored.contains(role) || AXSearch.isSecure(role: role, subrole: node.subrole) { continue }
            let page = web || role == "AXWebArea"
            let visible = node.frame.map { !$0.isEmpty && $0.intersects(clip) } ?? false
            if (page || !expectWeb), visible, role == "AXStaticText" || role == "AXHeading" || role == "AXTextArea" {
                let text: String
                if role == "AXTextArea" {
                    guard let value = node.attr(kAXVisibleCharacterRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID()
                    else { continue }
                    var r = CFRange()
                    guard AXValueGetValue(value as! AXValue, .cfRange, &r), r.location >= 0, r.length > 0 else { continue }
                    r.length = min(12000, r.length)
                    guard let range = AXValueCreate(.cfRange, &r) else { continue }
                    var raw: CFTypeRef?
                    guard AXUIElementCopyParameterizedAttributeValue(node.element, kAXStringForRangeParameterizedAttribute as CFString,
                                                                     range, &raw) == .success else { continue }
                    text = raw as? String ?? ""
                } else {
                    text = node.value ?? node.title
                }
                let line = String(text.prefix(12000 - length)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty && line != result.last { result.append(line); length += line.count }
                if !line.isEmpty { continue }
            }
            for child in node.children.prefix(350).reversed() { stack.append((child, page)) }
        }
        return result.joined(separator: "\n")
    }
}
