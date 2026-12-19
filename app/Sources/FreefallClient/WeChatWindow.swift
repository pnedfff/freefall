import AppKit
import ApplicationServices
import FreefallCore
import ScreenCaptureKit
import Vision

/// The capture scope is a single verified window. No display-wide fallback, no disk
/// screenshots, and no use of Freefall's normal model/streaming path.
struct ChatWindow: Equatable {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect
    let layer: Int
    var protected = false
    // Missing metadata is different from an explicit "do not share".
    var sharingReported = true

    static func knownSharing(_ value: Int?) -> Bool {
        guard let value else { return false }
        return value == 0 || value == 1 || value == 2
    }

    static func visible(_ owner: pid_t) -> [ChatWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == owner,
                  let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  width >= 50, height >= 30, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.2 else { return nil }
            let sharing = (info[kCGWindowSharingState as String] as? NSNumber)?.intValue
            return ChatWindow(pid: owner, id: id, frame: CGRect(x: x, y: y, width: width, height: height),
                              layer: layer, protected: sharing == 0, sharingReported: knownSharing(sharing))
        }
    }

    var bounds: CGRect { CGRect(origin: .zero, size: frame.size) }
    var top: CGRect { CGRect(x: 0, y: 0, width: frame.width, height: 80) }
    var app: AXNode { AXNode.application(pid: pid) }

    func verify() throws {
        try Task.checkCancellation()
        guard !protected else { throw PickupIssue.windowPrivate }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let current = Self.visible(pid).first(where: { $0.id == id }) else { throw PickupIssue.interrupted }
        guard !current.protected else { throw PickupIssue.windowPrivate }
        guard current == self else { throw PickupIssue.interrupted }
    }

    func image() async throws -> CGImage {
        try verify()
        // connect() checked permission. ScreenCaptureKit still authorizes each capture.
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard let w = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid && $0.isOnScreen }),
                  w.frame.size == frame.size else { throw PickupIssue.interrupted }
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let cfg = SCStreamConfiguration()
            cfg.showsCursor = false
            cfg.ignoreShadowsSingleWindow = true
            // On a 1× external display a requested 2× image otherwise contains
            // the window in the top-left quarter and every click lands at half scale.
            cfg.scalesToFit = true
            if #available(macOS 14.2, *) { cfg.includeChildWindows = false }
            let scale = min(2, 4096 / max(frame.width, frame.height))
            cfg.width = Int(frame.width * scale)
            cfg.height = Int(frame.height * scale)
            try verify()
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            try verify()
            return img
        } catch let issue as PickupIssue { throw issue }
        catch { throw PickupIssue.capture }
    }

    func words(_ image: CGImage, in region: CGRect) throws -> [ChatWord] {
        try Task.checkCancellation()
        let scaleX = CGFloat(image.width) / frame.width, scaleY = CGFloat(image.height) / frame.height
        let rect = region.intersection(bounds).applying(CGAffineTransform(scaleX: scaleX, y: scaleY)).integral
        guard !rect.isNull, let crop = image.cropping(to: rect) else { return [] }
        let read = VNRecognizeTextRequest()
        read.recognitionLevel = .accurate
        read.recognitionLanguages = ["zh-Hans", "en-US"]
        read.usesLanguageCorrection = false
        read.minimumTextHeight = 0.008
        do { try VNImageRequestHandler(cgImage: crop, options: [:]).perform([read]) }
        catch { throw PickupIssue.capture }
        try Task.checkCancellation()
        return (read.results ?? []).compactMap { observation in
            guard let first = observation.topCandidates(1).first, first.confidence >= 0.30 else { return nil }
            let r = observation.boundingBox
            let box = CGRect(x: (rect.minX + rect.width * r.minX) / scaleX,
                             y: (rect.minY + rect.height * (1 - r.maxY)) / scaleY,
                             width: rect.width * r.width / scaleX, height: rect.height * r.height / scaleY)
            return ChatWord(first.string, box)
        }
    }

    func read(_ region: CGRect) async throws -> [ChatWord] {
        try words(await image(), in: region)
    }

    /// Process-targeted input, never HID. A change of foreground app, window id,
    /// size or position invalidates previously recognised coordinates.
    func click(_ local: CGPoint, button: MouseButton = .left) throws {
        try verify()
        let point = CGPoint(x: frame.minX + local.x, y: frame.minY + local.y)
        guard bounds.contains(local), Self.visible(pid).first(where: { $0.frame.contains(point) }) == self else {
            throw PickupIssue.interrupted
        }
        let right = button == .right
        let source = CGEventSource(stateID: .privateState)
        let events = try [right ? CGEventType.rightMouseDown : .leftMouseDown, right ? .rightMouseUp : .leftMouseUp].map { event -> CGEvent in
            guard let e = CGEvent(mouseEventSource: source, mouseType: event, mouseCursorPosition: point,
                                  mouseButton: right ? .right : .left) else { throw PickupIssue.interrupted }
            e.flags = []
            e.setIntegerValueField(.eventSourceUserData, value: Freefall.eventTag)
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            e.setIntegerValueField(CGEventPoster.windowUnderPointer, value: Int64(id))
            e.setIntegerValueField(CGEventPoster.windowThatCanHandle, value: Int64(id))
            return e
        }
        try verify()
        for event in events { event.postToPid(pid) }
    }

    func scrollUp(chatLeft: CGFloat) throws {
        let point = CGPoint(x: frame.minX + (frame.width + chatLeft) / 2, y: frame.minY + frame.height * 0.42)
        try verify()
        guard Self.visible(pid).first(where: { $0.frame.contains(point) }) == self else { throw PickupIssue.interrupted }
        try CGEventPoster().post(OSEvent(.scroll, x: point.x, y: point.y, dy: 9), to: .process(pid))
    }

    /// Limit accessibility checks to the top search strip; never write in the
    /// composer. A non-empty user search is left untouched.
    func searchField() -> AXNode? {
        let root = app
        AXUIElementSetMessagingTimeout(root.element, 0.35)
        let strip = CGRect(x: frame.minX + 35, y: frame.minY, width: min(400, frame.width * 0.49), height: 85)
        func visit(_ n: AXNode, _ depth: Int, _ remaining: inout Int) -> AXNode? {
            guard depth <= 12, remaining > 0 else { return nil }
            remaining -= 1
            if let f = n.frame, !f.isEmpty, !strip.intersects(f) { return nil }
            if n.isText, !n.isSecure, let f = n.frame, strip.contains(CGPoint(x: f.midX, y: f.midY)),
               n.subrole == kAXSearchFieldSubrole || n.role == "AXSearchField" ||
                [n.string(kAXPlaceholderValueAttribute) ?? "", n.title, n.label].contains(where: { ["搜索","搜尋","Search"].contains($0) }) {
                return n
            }
            for child in n.children {
                if let found = visit(child, depth + 1, &remaining) { return found }
            }
            return nil
        }
        var remaining = 100
        for window in root.windows where window.frame == frame {
            if let field = visit(window, 0, &remaining) { return field }
        }
        return nil
    }
}
