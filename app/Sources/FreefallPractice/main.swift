import AppKit
import FreefallCore
import SwiftUI

/// A separate application, not a mode switch in the live controller.
final class PracticeDelegate: NSObject, NSApplicationDelegate {
    let model = PracticeModel(lesson: .stack, voice: LocalPracticeVoice())
    var window: NSWindow?
    let checking = CommandLine.arguments.contains("--verify-offline")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let host = NSHostingView(rootView: PracticeView(model: model))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                         styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window = w
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.title = "Freefall · 离线练习"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        if checking {
            // Exercise the bundled app without bringing it forward. No automatic approval.
            host.layoutSubtreeIfNeeded()
            guard host.bounds.width > 0, host.bounds.height > 0 else { exit(2) }
            let audio = Bundle.main.url(forResource: "PracticeAudio", withExtension: nil)
            if audio != nil && !model.hasVoice { exit(4) }
            print("Narration:", model.hasVoice ? "available, muted" : "not bundled")
            model.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 19) { [self] in
                guard model.reachedGoal, model.deepestStack == 2, model.session.suspendedTasks.isEmpty,
                      model.desktop.marks == ["项目", "明天", "搜索"], model.desktop.front == SampleDesktop.browser,
                      model.desktop.written.isEmpty, model.desktop.pressed.isEmpty else { exit(3) }
                print("Verified two interruptions; actual marks:", model.desktop.marks)
                model.choose(.revise)
                model.start()
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [self] in
                    guard model.reachedGoal, model.desktop.highlight == "明天",
                          model.desktop.written.isEmpty, model.desktop.pressed.isEmpty else { exit(3) }
                    print("Verified offline practice: calendar correction, no click or write")
                    exit(0)
                }
            }
            return
        }
        installMenus()
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installMenus() {
        let menu = NSMenu()
        let root = menu.addItem(withTitle: "Freefall 练习", action: nil, keyEquivalent: "")
        let app = NSMenu()
        app.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        app.addItem(.separator())
        app.addItem(withTitle: "退出练习", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        root.submenu = app
        let lesson = menu.addItem(withTitle: "练习", action: nil, keyEquivalent: "")
        let practice = NSMenu(title: "练习")
        practice.addItem(withTitle: "开始或暂停演示", action: #selector(toggle), keyEquivalent: "p").target = self
        practice.addItem(withTitle: "停止", action: #selector(stop), keyEquivalent: ".").target = self
        practice.addItem(withTitle: "从头练习", action: #selector(restart), keyEquivalent: "r").target = self
        lesson.submenu = practice
        let edit = menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "")
        let actions = NSMenu(title: "编辑")
        actions.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = actions
        NSApp.mainMenu = menu
    }

    @objc private func toggle() {
        if model.paused { model.resume() }
        else if model.busy { model.pause() }
        else if model.review == nil { model.start() }
    }

    @objc private func stop() { model.stop() }
    @objc private func restart() { model.reset() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// The local bundler uses exactly the transcript strings shown by this build.
if CommandLine.arguments.dropFirst().first == "--narration-script" {
    for lesson in TogetherGuide.sequence {
        for (i, line) in lesson.script.enumerated() {
            if let sentence = line.last {
                // Without spaces the system voice reads AGY as a single word.
                print(lesson.clip(i) + "\t" + sentence.replacingOccurrences(of: "AGY", with: "A G Y") + "。")
            }
        }
    }
    exit(0)
}

let app = NSApplication.shared
let delegate = PracticeDelegate()
app.setActivationPolicy(delegate.checking ? .prohibited : .regular)
app.delegate = delegate
withExtendedLifetime(delegate) { app.run() }
