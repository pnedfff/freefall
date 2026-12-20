import AppKit
import SwiftUI
import AVFoundation

@available(macOS 26.0,*)
@MainActor final class Host: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    var call:Conversation!
    private var window:NSWindow!
    private var item:NSStatusItem?
    private var pauseItem:NSMenuItem?
    private var standbyItem:NSMenuItem?
    private var lockItem:NSMenuItem?
    private var restoreItem:NSMenuItem?
    private var displayAsleep=false
    private var dataLocked=false
    /// `--owner-setup` was given and has not been acted on or withdrawn.
    private var setupAsked=false
    private var descriptionItem:NSMenuItem?
    private var readItem:NSMenuItem?
    private var helpItem:NSMenuItem?
    private var voiceMenu=NSMenu()
    private var showItem:NSMenuItem?
    private var ownerItem:NSMenuItem?
    /// "只听我说": one filter for the whole run of the app, shared by every
    /// call. Built on first use, so a synthetic run never builds the real one.
    private lazy var owner = OwnerFilter.standard()
    /// `--synthetic` only: the stand-ins behind the filter of that run.
    private var ownerStage:OwnerChecks.Stage?
    private var dry = false
    private var voiceItem:NSMenuItem?
    private var quitItem:NSMenuItem?
    private var endItem:NSMenuItem?
    private var shortcut:Any?
    private var invitation:Invitation?
    private let glyph = DialMark.symbol(19,template:true)

    func applicationDidFinishLaunching(_ note:Notification) {
        let args = CommandLine.arguments
        let dry = args.contains("--synthetic")
        let path = args.firstIndex(of:"--events").flatMap { i in i+1<args.count ? args[i+1] : nil }
        let frame = NSRect(x:0,y:0,width:476,height:348)
        window = NSWindow(contentRect:frame,styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "随声·对话"
        window.isRestorable = false
        window.sharingType = .none
        self.dry = dry
        if dry {
            // Memory, a rule and a button stand behind the filter here: no
            // keychain, verifier process, microphone or permission.
            let stage=OwnerChecks.Stage()
            ownerStage=stage
            call=Conversation(nil,synthetic:true,owner:stage.filter)
            let host=NSHostingView(rootView:ConversationView(call:call))
            window.contentView=host
            window.appearance = NSAppearance(named:.aqua)
            window.setFrameOrigin(.init(x:-19000,y:-19000));window.orderBack(nil)
            Task { await self.simulate(host) }
            return
        }
        configureMenu()
        window.center()
        invitation=Invitation { [weak self] path in
            guard let self else {return}
            if !self.call.ended {
                let declined=LabChannel(path:path)
                declined.send("busy");declined.finish()
                return
            }
            self.bind(path)
        }
        bind(path)
        // Four different things. A display going to sleep (and protected data
        // going away, below) are the only signs of a locked screen an app is
        // given. Neither proves a lock, and a lock that sends neither is not
        // noticed: the option works only when the system sends a signal. The
        // machine going to sleep and a user switch always close the microphone.
        let notifications = NSWorkspace.shared.notificationCenter
        notifications.addObserver(self,selector:#selector(displaySlept),name:NSWorkspace.screensDidSleepNotification,object:nil)
        notifications.addObserver(self,selector:#selector(displayWoke),name:NSWorkspace.screensDidWakeNotification,object:nil)
        notifications.addObserver(self,selector:#selector(systemSleeps),name:NSWorkspace.willSleepNotification,object:nil)
        notifications.addObserver(self,selector:#selector(sessionLeft),name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        shortcut = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.hideAndMute();return nil }
            return e
        }
        if !args.contains("--background") {show()}
        // `--owner-setup`, given at launch and only then: once the store
        // has answered, show the window with the notice of "只听我说" (or
        // its management view when a record exists). That is all it does.
        // No microphone is opened and nothing is enrolled, saved or sent;
        // "开始登记" is still the user's own click. A lock or sleep signal,
        // a hang-up, a closed window or a later call in the meantime
        // withdraws the request.
        if args.contains("--owner-setup") {
            setupAsked=true
            let first=call
            Task { [weak self] in
                await first?.owner.settle()
                guard let self, self.setupAsked, let first, self.call === first, first.stage != .done else {return}
                self.setupAsked=false
                guard !self.displayAsleep, !self.dataLocked, NSApp.isProtectedDataAvailable else {return}
                self.ownerSetup()
            }
        }
    }
    func bind(_ path:String?) {
        // A call that comes later does not inherit the launch request.
        setupAsked=false
        call = Conversation(path,owner:owner)
        window.contentView=NSHostingView(rootView:ConversationView(call:call))
        call.onState={ [weak self] state in self?.showState(state) }
        showState(call.stage)
        call.warm()
        if call.pipe.openForTests && item?.button?.image?.isTemplate==true && !window.isVisible {
            call.pipe.send(invitation == nil ? "menu_only" : "resident")
        }
    }

    func configureMenu() {
        let button = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        item = button
        let menu=buildMenu()
        button.menu=menu
        button.button?.image = glyph
        button.button?.imagePosition = .imageLeading
    }
    /// Put a glyph on a row. From macOS 27 a menu hides its items' images
    /// unless a row asks for its own to be shown, so every row with a real
    /// symbol asks, each time the symbol is set. An empty canvas asks to be
    /// kept back: there is nothing on it to show.
    private func place(_ glyph:MenuGlyph,on row:NSMenuItem?) {
        guard let row else {return}
        row.image = glyph.image
        if #available(macOS 27.0,*) {
            if glyph == .blank {row.preferredImageVisibility = .hidden} else {row.preferredImageVisibility = .visible}
        }
    }
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        func add(_ title:String,_ action:Selector?) -> NSMenuItem {
            let value = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            value.target = self
            return value
        }
        // Every row carries a system symbol on the same small canvas (see
        // MenuGlyph), so the menu stays the native one: its own font, row
        // height, highlight and dimming. Rows whose action changes with the
        // call get their symbol in `showState`, next to their title. The
        // note row gets an empty canvas, only to keep the titles in a column.
        descriptionItem = add("随声·对话",nil)
        descriptionItem?.isEnabled = false
        menu.addItem(.separator())
        pauseItem = add("接通对话",#selector(pause))
        standbyItem = add("本机待命",#selector(standby))
        lockItem = add("锁屏时允许双呼对话",#selector(toggleLockWake))
        place(.lockWake,on:lockItem)
        lockItem?.toolTip = "默认关闭，只对本次通话有效。只有系统发出熄屏或数据保护信号时才生效，不保证识别每一次锁屏。生效后只保留本机待命：叫「小K小K」可继续普通对话，不读也不切换会话；正在选择或预览会话时直接关麦。关掉这一项、整机睡眠和切换用户都会关麦。"
        restoreItem = add("我已解锁，恢复完整对话",#selector(restoreDesk))
        place(.unlock,on:restoreItem)
        showItem = add("显示对话",#selector(show))
        place(.window,on:showItem)
        helpItem = add("贴近麦克风说话",nil)
        helpItem?.isEnabled=false
        place(.blank,on:helpItem)
        menu.addItem(.separator())
        // "只听我说": opens the setup in the window. Its title and symbol
        // say where the filter stands; `showState` keeps them current.
        ownerItem = add("只听我说…",#selector(ownerSetup))
        ownerItem?.toolTip = "只把像你的声音转成文字。先自然说三句话登记，不用照读；声音特征只存在这台 Mac 的钥匙串里，可随时暂停或删除。这是筛选，不是身份验证。"
        place(.ownerOff,on:ownerItem)
        let choices=add("回复声音",nil)
        place(.voice,on:choices)
        voiceItem=choices
        voiceMenu=NSMenu()
        voiceMenu.autoenablesItems = false
        choices.submenu=voiceMenu
        for tone in VoiceTone.allCases {
            let opt=voiceMenu.addItem(withTitle:tone.title,action:#selector(choose(_:)),keyEquivalent:"")
            opt.representedObject=tone.rawValue;opt.target=self
        }
        readItem=add("暂停朗读",#selector(toggleReading))
        endItem=add("挂断本次会话",#selector(end))
        place(.hangUp,on:endItem)
        menu.addItem(.separator())
        quitItem=add("退出随声·对话",#selector(quit))
        place(.quit,on:quitItem)
        return menu
    }
    func menuWillOpen(_ menu:NSMenu) {showState(call.stage)}
    func showState(_ state:Conversation.State) {
        let open = state == .listening || state == .standby
        let title:String
        // The first row says what the call is doing, in a word and a symbol.
        let status:MenuGlyph
        switch state {
        case .warming:title="准备中";status = .warming
        case .connecting:title="连接中";status = .connecting
        case .ready:title="已连接 · 麦克风关闭";status = .connected
        case .listening:title="通话中";status = .talking
        case .muted:title="已静音";status = .muted
        case .standby:title=call.guarded ? "受限待命" : "本机待命";status = call.guarded ? .restricted : .standby
        case .done,.offline:title="等待连接";status = .waiting
        }
        // The enrolment of "只听我说" has its own microphone session. While
        // it is open the status says so, whatever the call's state is.
        let enrolling = call.owner.capturing
        item?.button?.title = enrolling ? " 登记中" : open ? (state == .standby ? " 待命":" 通话中") : ""
        item?.button?.toolTip = "随声·对话 · "+(enrolling ? "登记中" : title)
        descriptionItem?.title = "随声·对话 · "+(enrolling ? "登记中 · 麦克风只用于登记" : title)
        place(enrolling ? .enrolling : status,on:descriptionItem)
        // A row's symbol is what choosing it will do now, like its title.
        // No call is opened while the setup is on the screen.
        pauseItem?.isEnabled = open || call.owner.setup == nil
        pauseItem?.title = open ? "静音并关闭麦克风" : state == .muted ? "继续对话" : "接通对话"
        place(open ? .mute : state == .muted ? .unmute : .connect,on:pauseItem)
        pauseItem?.isHidden = !open && !call.canBegin
        standbyItem?.isHidden = !open
        standbyItem?.title = state == .standby ? "继续对话":"本机待命 · 叫小K小K唤醒"
        place(state == .standby ? .wake : .rest,on:standbyItem)
        // Offered only to a call the user has connected. Never on by default.
        lockItem?.isHidden = !(open || call.lockWake) || call.ended
        lockItem?.isEnabled = open || call.lockWake
        lockItem?.state = call.lockWake ? .on : .off
        restoreItem?.isHidden = !call.guarded
        restoreItem?.isEnabled = call.deskOpen
        helpItem?.isHidden = !(call.canBegin || state == .standby || call.ended)
        helpItem?.title = call.ended ? "请从编程会话启动 bridge.py" :
            state == .standby ? "仍开麦，仅在本机听唤醒词" : "接通后转写发给当前桥接终端"
        endItem?.isHidden = call.ended
        readItem?.isHidden=call.ended
        switch call.owner.standing {
        case .on:ownerItem?.title="只听我说 · 已启用…";place(.ownerOn,on:ownerItem)
        case .paused:ownerItem?.title="只听我说 · 已暂停…";place(.ownerPaused,on:ownerItem)
        case .blocked:ownerItem?.title="只听我说 · 需要处理…";place(.ownerBlocked,on:ownerItem)
        case .none,.checking:ownerItem?.title="只听我说…";place(.ownerOff,on:ownerItem)
        }
        readItem?.title = call.voiceState == .failed ? "重试朗读" : call.readAloud ? "暂停朗读" : "打开朗读"
        place(call.voiceState == .failed ? .retryReading : call.readAloud ? .pauseReading : .resumeReading,on:readItem)
        // The tick stays. One small loudspeaker marks the voice in use; the
        // other rows get an empty canvas instead of nine of the same symbol.
        for opt in voiceMenu.items {
            let chosen = (opt.representedObject as? String)==call.tone.rawValue
            opt.state = chosen ? .on : .off
            place(chosen ? .voiceInUse : .blank,on:opt)
        }
    }
    @objc func pause() {if call.connected {call.mute()} else if call.canBegin {call.start()}}
    @objc func standby() {if call.stage == .standby {call.resume()} else {call.standby()}}
    @objc func end() {setupAsked=false;call.finish()}
    @objc func choose(_ sender:NSMenuItem) {
        if let raw=sender.representedObject as? String,let voice=VoiceTone(rawValue:raw) {call.choose(voice)}
    }
    @objc func toggleReading(){call.toggleReading()}
    @objc func show() {window.deminiaturize(nil);window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)}
    @objc func toggleLockWake() {call.allowLockWake(!call.lockWake)}
    /// Opens the setup of "只听我说" in the window. The call is muted
    /// first, and nothing is captured by opening it.
    @objc func ownerSetup() {
        call.openOwnerSetup()
        showState(call.stage)
        if !dry {show()}
    }
    /// A click at the desk, and only while the system reports the display
    /// awake and protected data available. That report is not proof of an
    /// unlock either; the click is the user's own statement.
    @objc func restoreDesk() {call.confirmDesk(protectedDataAvailable:NSApp.isProtectedDataAvailable)}

    // These notifications are hints about our own microphone, not proof of
    // a lock, an unlock or who is at the keyboard. Nothing here locks,
    // unlocks, reads the screen or keeps the machine awake.
    private func reportDesk() {
        call?.desk(open:!displayAsleep && !dataLocked && NSApp.isProtectedDataAvailable)
    }
    @objc func displaySlept() {displayAsleep=true;setupAsked=false;call?.away(.screenLocked)}
    @objc func displayWoke() {displayAsleep=false;reportDesk()}
    @objc func systemSleeps() {setupAsked=false;call?.away(.systemSleep)}
    @objc func sessionLeft() {setupAsked=false;call?.away(.sessionSwitched)}
    func applicationProtectedDataWillBecomeUnavailable(_ notification:Notification) {
        dataLocked=true
        setupAsked=false
        call?.away(.screenLocked)
    }
    func applicationProtectedDataDidBecomeAvailable(_ notification:Notification) {
        dataLocked=false
        reportDesk()
    }
    @objc func quit() {call.finish();NSApp.terminate(nil)}
    func hideAndMute() {setupAsked=false;call.closeOwnerSetup();call.mute();window.orderOut(nil)}
    func windowShouldClose(_ sender:NSWindow)->Bool {hideAndMute();return false}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {show();return false}
    func applicationWillTerminate(_ notification:Notification) {
        invitation?.close()
        if let shortcut {NSEvent.removeMonitor(shortcut)}
        call?.finish()
        if let item {NSStatusBar.system.removeStatusItem(item)}
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}

    /// `--synthetic` only. Every row that can be seen, in the menu and in
    /// the voice list, carries a template image on the shared canvas.
    /// On macOS 27 and later an image alone is not enough: a row with a
    /// real symbol must also ask for it to be shown, and an empty canvas
    /// must ask to be kept back.
    private func glyphs(_ menu:NSMenu,_ spot:String) {
        for row in menu.items+voiceMenu.items where !row.isSeparatorItem && !row.isHidden {
            precondition(row.image?.size == MenuGlyph.size && row.image?.isTemplate == true,spot+" "+row.title)
            precondition(asks(row,shown:row.image !== MenuGlyph.blank.image),spot+" "+row.title)
        }
    }
    /// `--synthetic` only. Whether a row asks for its image to be shown, or
    /// to be kept back. Before macOS 27 there is nothing to ask.
    private func asks(_ row:NSMenuItem?,shown:Bool)->Bool {
        guard #available(macOS 27.0,*) else {return true}
        guard let row else {return false}
        return shown ? row.preferredImageVisibility == .visible : row.preferredImageVisibility == .hidden
    }
    /// `--synthetic` only. The menu through the states of a call, driven by
    /// the rows' own actions: the symbol follows what a row does now, and
    /// the actions do what they did. Nothing here opens a microphone: in
    /// this run `start` does nothing, and the desk is confirmed with a
    /// made-up answer instead of asking the machine.
    private func menuStates(_ menu:NSMenu) {
        precondition(call.stage == .listening && !call.guarded && !call.lockWake)
        // Standby and back, by the same row.
        standby()
        precondition(call.stage == .standby && descriptionItem?.image === MenuGlyph.standby.image)
        precondition(standbyItem?.title == "继续对话" && standbyItem?.image === MenuGlyph.wake.image)
        precondition(pauseItem?.image === MenuGlyph.mute.image && helpItem?.isHidden == false)
        precondition(asks(descriptionItem,shown:true) && asks(standbyItem,shown:true) && asks(pauseItem,shown:true) && asks(helpItem,shown:false))
        glyphs(menu,"standby")
        standby()
        precondition(call.stage == .listening && standbyItem?.image === MenuGlyph.rest.image)
        precondition(descriptionItem?.image === MenuGlyph.talking.image)
        // Reading aloud: pause, resume, and retry after a failure.
        toggleReading();showState(call.stage)
        precondition(!call.readAloud && readItem?.title == "打开朗读" && readItem?.image === MenuGlyph.resumeReading.image)
        precondition(asks(readItem,shown:true))
        toggleReading();showState(call.stage)
        precondition(call.readAloud && readItem?.title == "暂停朗读" && readItem?.image === MenuGlyph.pauseReading.image)
        precondition(asks(readItem,shown:true))
        call.voiceState = .failed;showState(call.stage)
        precondition(readItem?.title == "重试朗读" && readItem?.image === MenuGlyph.retryReading.image)
        precondition(asks(readItem,shown:true))
        call.voiceState = .available;showState(call.stage)
        precondition(readItem?.image === MenuGlyph.pauseReading.image)
        // A voice from the submenu: one tick, one mark, and back again.
        let before=call.tone
        choose(voiceMenu.items[8]);showState(call.stage)
        precondition(call.tone == .zf_003 && voiceMenu.items[8].state == .on)
        precondition(voiceMenu.items.filter{$0.state == .on}.count == 1)
        precondition(voiceMenu.items.filter{$0.image === MenuGlyph.voiceInUse.image}.map{$0.title} == [VoiceTone.zf_003.title])
        // The request to be shown moves with the voice: on for the one in
        // use, off for the one that was.
        precondition(voiceMenu.items.enumerated().allSatisfy{asks($0.element,shown:$0.offset == 8)})
        if let back=voiceMenu.items.first(where:{($0.representedObject as? String) == before.rawValue}) {choose(back)}
        showState(call.stage)
        precondition(call.tone == before && voiceMenu.items.filter{$0.state == .on}.count == 1)
        precondition(voiceMenu.items.allSatisfy{asks($0,shown:$0.state == .on)})
        // Restricted standby: the lock option ticked, the first row a
        // shield, and the confirmation row there, dimmed until the desk
        // is reported open.
        toggleLockWake()
        precondition(call.lockWake && lockItem?.state == .on && lockItem?.image === MenuGlyph.lockWake.image)
        call.away(.screenLocked)
        precondition(call.stage == .standby && call.guarded && descriptionItem?.image === MenuGlyph.restricted.image)
        precondition(restoreItem?.isHidden == false && restoreItem?.isEnabled == false && restoreItem?.image === MenuGlyph.unlock.image)
        precondition(standbyItem?.image === MenuGlyph.wake.image)
        precondition(asks(descriptionItem,shown:true) && asks(lockItem,shown:true) && asks(restoreItem,shown:true) && asks(standbyItem,shown:true))
        glyphs(menu,"restricted")
        call.desk(open:true)
        precondition(restoreItem?.isEnabled == true && call.guarded)
        call.confirmDesk(protectedDataAvailable:true)
        precondition(!call.guarded && restoreItem?.isHidden == true && descriptionItem?.image === MenuGlyph.standby.image)
        toggleLockWake()
        precondition(!call.lockWake && lockItem?.state == .off && call.stage == .standby)
        standby()
        precondition(call.stage == .listening)
        // Mute, and the row that would continue.
        pause()
        precondition(call.stage == .muted && descriptionItem?.image === MenuGlyph.muted.image)
        precondition(pauseItem?.title == "继续对话" && pauseItem?.image === MenuGlyph.unmute.image && pauseItem?.isHidden == false)
        precondition(standbyItem?.isHidden == true && lockItem?.isHidden == true)
        precondition(asks(descriptionItem,shown:true) && asks(pauseItem,shown:true) && asks(readItem,shown:true))
        glyphs(menu,"muted")
        pause()
        precondition(call.stage == .muted)
        call.change(.listening)
        precondition(pauseItem?.image === MenuGlyph.mute.image)
    }

    /// `--synthetic` only. "只听我说" on the rendered window and in the
    /// menu: from the menu row, through the notice, the three sentences
    /// and the explicit save, to a call that goes through the filter, a
    /// pause and a confirmed deletion. The store is memory, the verifier a
    /// rule and the microphone a button; the call ends as it began.
    private func ownerStates(_ menu:NSMenu,_ stage:OwnerChecks.Stage,_ snap:(String) async -> Void) async {
        await call.owner.settle()
        showState(call.stage)
        precondition(call.stage == .listening && call.owner.standing == .none && call.owner.setup == nil)
        precondition(ownerItem?.title == "只听我说…" && ownerItem?.image === MenuGlyph.ownerOff.image && asks(ownerItem,shown:true))
        // The menu row mutes the call and opens the notice. Nothing is
        // captured, and while the setup is on the screen the menu does not
        // offer to open a call.
        ownerSetup()
        precondition(call.stage == .muted && call.owner.setup == .notice && stage.starts == 0 && stage.wires.isEmpty)
        precondition(stage.vault.raw == nil && !stage.marker.required)
        precondition(pauseItem?.title == "继续对话" && pauseItem?.isEnabled == false)
        await snap("owner-notice")
        await OwnerChecks.enrol(call,stage,snap) {
            // The enrolment's microphone is open: the first row says so,
            // not "已静音", and a call still cannot be opened beside it.
            self.showState(self.call.stage)
            precondition(self.descriptionItem?.title == "随声·对话 · 登记中 · 麦克风只用于登记")
            precondition(self.descriptionItem?.image === MenuGlyph.enrolling.image && self.asks(self.descriptionItem,shown:true))
            precondition(self.pauseItem?.isEnabled == false)
            self.pause()
            precondition(self.call.stage == .muted && stage.open.count == 1 && self.call.owner.capturing)
            self.glyphs(menu,"enrolling")
        }
        showState(call.stage)
        precondition(descriptionItem?.title == "随声·对话 · 已静音" && descriptionItem?.image === MenuGlyph.muted.image)
        window.appearance = NSAppearance(named:.darkAqua)
        await snap("owner-review-dark")
        window.appearance = NSAppearance(named:.aqua)
        // Only "保存并启用" stores anything, and no microphone opens after it.
        await call.owner.save()
        precondition(call.owner.standing == .on && stage.vault.raw != nil && stage.open.isEmpty && call.stage == .muted)
        await snap("owner-saved")
        // "接通对话" on that view: the user's own click closes the setup
        // and opens a call, which goes through the filter.
        call.connectAfterSetup()
        await call.settle()
        showState(call.stage)
        precondition(call.stage == .listening && call.owner.setup == nil && stage.open.count == 1 && pauseItem?.isEnabled == true)
        precondition(ownerItem?.title == "只听我说 · 已启用…" && ownerItem?.image === MenuGlyph.ownerOn.image && asks(ownerItem,shown:true))
        glyphs(menu,"owner on")
        await OwnerChecks.talk(call,stage,snap)
        // The row again: the call is muted first, then the management view.
        ownerSetup()
        precondition(call.stage == .muted && call.owner.setup == .manage && stage.open.isEmpty)
        await snap("owner-manage")
        await call.owner.enable(false)
        showState(call.stage)
        precondition(ownerItem?.title == "只听我说 · 已暂停…" && ownerItem?.image === MenuGlyph.ownerPaused.image && asks(ownerItem,shown:true))
        precondition(pauseItem?.title == "继续对话" && pauseItem?.isHidden == false && pauseItem?.isEnabled == false)
        await snap("owner-paused")
        // Back in the call window: the labelled entry beside "继续对话".
        call.closeOwnerSetup()
        showState(call.stage)
        precondition(call.owner.setup == nil && pauseItem?.isEnabled == true && call.stage == .muted)
        await snap("owner-entry-paused")
        ownerSetup()
        call.owner.askDelete()
        await snap("owner-delete")
        await call.owner.delete()
        precondition(call.owner.standing == .none && stage.vault.raw == nil && !stage.marker.required)
        call.closeOwnerSetup()
        showState(call.stage)
        precondition(ownerItem?.title == "只听我说…" && ownerItem?.image === MenuGlyph.ownerOff.image && call.owner.setup == nil)
        glyphs(menu,"owner off")
        await snap("owner-entry")
        // In this run a call without the filter opens no microphone at all.
        pause()
        await call.settle()
        precondition(call.stage == .muted && stage.open.isEmpty)
        call.change(.listening)
    }

    func simulate(_ host:NSView) async {
        let location = URL(fileURLWithPath:CommandLine.arguments[2]).appendingPathComponent("render")
        func snap(_ name:String) async {
            try? await Task.sleep(nanoseconds:240_000_000)
            host.layoutSubtreeIfNeeded()
            let b = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:b)
            try! b.representation(using:.png,properties:[:])!.write(to:location.appendingPathComponent("bridge-"+name+".png"))
        }
        call.warm()
        // The store behind "只听我说" is memory here. Once it has answered,
        // "not set up" is known and `start` does nothing in this run.
        await call.owner.settle()
        precondition(call.stage == .ready && call.owner.standing == .none)
        precondition(call.cueReady)
        precondition(TurnText.looksLikeEcho("请将",of:"请讲"))
        precondition(!TurnText.looksLikeEcho("继续",of:"请讲"))
        let menu=buildMenu()
        call.onState={ [weak self] state in self?.showState(state) }
        showState(call.stage)
        precondition(menu.items.contains {$0.title=="接通对话" && !$0.isHidden})
        precondition(glyph.isTemplate && glyph.size.width==19 && call.tone == .zf_001)
        // The five earlier voices keep their places; the four Kokoro voices follow.
        precondition(voiceMenu.items.count==9 && voiceMenu.items[7].state == .on)
        precondition(voiceMenu.items.map{$0.representedObject as? String ?? ""}.suffix(4) == ["zm_013","zm_029","zf_001","zf_003"])
        precondition(lockItem?.isHidden == true && lockItem?.state == .off && restoreItem?.isHidden == true)
        // The menu's symbols. Each is a system symbol that exists here, no
        // two are the same, and all share one canvas no taller than a row.
        let known=MenuGlyph.allCases.filter{$0 != .blank}
        precondition(known.allSatisfy{$0.symbolName != nil})
        precondition(Set(known.compactMap{$0.symbolName}).count == known.count)
        precondition(MenuGlyph.allCases.allSatisfy{$0.image.isTemplate && $0.image.size == MenuGlyph.size})
        precondition(MenuGlyph.size.height <= 20 && MenuGlyph.size.width <= 24 && MenuGlyph.size.height >= 12)
        // Connected, microphone closed: the rows say so, and every old
        // entry is still there with its own action, target and no shortcut.
        glyphs(menu,"ready")
        precondition(descriptionItem?.image === MenuGlyph.connected.image && pauseItem?.image === MenuGlyph.connect.image)
        precondition(readItem?.image === MenuGlyph.pauseReading.image && helpItem?.image === MenuGlyph.blank.image)
        precondition(showItem?.image === MenuGlyph.window.image && voiceItem?.image === MenuGlyph.voice.image)
        precondition(endItem?.image === MenuGlyph.hangUp.image && quitItem?.image === MenuGlyph.quit.image)
        // macOS 27 hides item images unless a row asks: every row with a
        // real symbol asks, shown or not just now; the note row does not.
        for row in [descriptionItem,pauseItem,standbyItem,lockItem,restoreItem,showItem,ownerItem,voiceItem,readItem,endItem,quitItem] {
            precondition(asks(row,shown:true),row?.title ?? "")
        }
        precondition(ownerItem?.title == "只听我说…" && ownerItem?.image === MenuGlyph.ownerOff.image && ownerItem?.isHidden == false)
        precondition(ownerItem?.action == #selector(ownerSetup) && ownerItem?.target === self && ownerItem?.keyEquivalent == "")
        precondition(asks(helpItem,shown:false))
        precondition(voiceMenu.items.enumerated().allSatisfy{asks($0.element,shown:$0.offset == 7)})
        for (row,action) in [(pauseItem,#selector(pause)),(standbyItem,#selector(standby)),(lockItem,#selector(toggleLockWake)),
                             (restoreItem,#selector(restoreDesk)),(showItem,#selector(show)),(readItem,#selector(toggleReading)),
                             (endItem,#selector(end)),(quitItem,#selector(quit))] {
            precondition(row?.action == action && row?.target === self && row?.keyEquivalent == "",row?.title ?? "")
        }
        precondition(descriptionItem?.isEnabled == false && helpItem?.isEnabled == false && voiceItem?.submenu === voiceMenu)
        precondition(voiceMenu.items.allSatisfy{$0.action == #selector(choose(_:)) && $0.target === self})
        // Voices: names and order as they were, the tick on the one in use,
        // and one small mark beside it instead of a symbol on every row.
        precondition(voiceMenu.items.map{$0.title} == VoiceTone.allCases.map{$0.title})
        precondition(voiceMenu.items[7].image === MenuGlyph.voiceInUse.image)
        precondition(voiceMenu.items.filter{$0.image === MenuGlyph.blank.image}.count == 8)
        choose(voiceMenu.items[3]);precondition(call.tone == .serena)
        showState(call.stage)
        precondition(voiceMenu.items[3].state == .on && voiceMenu.items[3].image === MenuGlyph.voiceInUse.image)
        precondition(voiceMenu.items[7].state == .off && voiceMenu.items[7].image === MenuGlyph.blank.image)
        precondition(voiceMenu.items.enumerated().allSatisfy{asks($0.element,shown:$0.offset == 3)})
        choose(voiceMenu.items[0]);precondition(call.tone == .aiden)
        PreviewChecks.pure()
        precondition(!TurnText.isPause("我想了解一下静音功能"))
        precondition(TurnText.isPause("打开静音。") && TurnText.isPause("静音"))
        precondition(SpokenThought.join("这条会话不用。","不用切换。") == "这条会话不用切换。")
        precondition(DoubleWake.suffix(in:"随声附和。") == nil)
        precondition(TurnText.looksLikeEcho(TurnText.key("是1.28倍速"),of:TurnText.key("是一点二八倍速，再试一遍。")))
        precondition(TurnText.looksLikeEcho(TurnText.key("每分钟203字"),of:TurnText.key("每分钟二百零三字")))
        precondition(TurnText.isSoundCheck("Hello，hello！"))
        precondition(!TurnText.isSoundCheck("小K，我想问一个问题。"))
        precondition(!TurnText.isSoundCheck("我想把这句改成听得见吗"))
        var timing=VoiceTiming()
        timing.append(id:1,start:0,end:1,words:"我们先看",newTurn:true)
        timing.append(id:2,start:1.7,end:4,words:"界面设计是否合理",newTurn:false)
        precondition(timing.rate == "约 3.0 字/秒")
        timing.revise("第二句有 Swift",id:2);precondition(timing.rate == nil)
        print("MARK",glyph.size,"TONE",call.tone.rawValue,"menu",menu.items.count)
        precondition(TurnText.looksLikeEcho("这个功能可以",of:"我觉得这个功能可以简化"))
        precondition(!TurnText.looksLikeEcho("别替我点",of:"可以让它试一试"))
        await snap("ready")
        let savedNotice = call.notice
        call.notice = Conversation.connectionTip
        call.change(.offline)
        await snap("offline")
        call.notice = savedNotice
        call.change(.ready)
        var t = 0.0
        func send(_ text:String,_ final:Bool = true) {
            call.hear(SpokenSegment(text:text,start:t,end:t+0.9,final:final))
            t += 1.1
        }
        call.change(.listening)
        call.readAloud = true
        send("嗯");send("啊")
        precondition(call.turn == 0)
        await snap("listening")
        send("我想");send("让 Finder 里的文件先按日期分组。")
        precondition(call.turn == 1 && call.me.hasPrefix("我想让"))
        call.receive(["line":"1","reply":"先显示分组预览，不移动文件。按创建日期，还是修改日期？"])
        precondition(call.answered == 1 && call.reply.contains("修改日期"))
        await snap("reply")
        call.speaking = true
        send("等等",false)
        precondition(!call.speaking)
        send("不对，我想先讨论交互。")
        call.receive(["line":"1","reply":"这条迟到的回复不能显示。"])
        precondition(call.turn == 2 && !call.reply.contains("迟到"))
        call.receive(["line":"2","reply":"好，先聊交互。你希望它默认展开分组，还是只显示数量？"])
        window.appearance = NSAppearance(named:.darkAqua)
        await snap("dark")
        send("回到待命")
        send("无关的环境对话");send("这个小K怎么写");send("小K",false)
        precondition(call.stage == .standby && call.turn == 2 && call.me.isEmpty && call.reply.isEmpty)
        send("小 K，接着说。"); send("你好随声");send("恢复对话")
        precondition(call.stage == .standby && call.turn == 2)
        await snap("double-wake")
        send("小 K，小 K，接着说。")
        precondition(call.turn == 3 && call.me == "接着说。")
        call.standby()
        send("小K")
        precondition(call.stage == .standby && call.turn==3)
        send("小K")
        precondition(call.stage == .listening && call.turn==3)
        call.standby()
        send("小K小K，打开静音。");send("别发送这句")
        precondition(call.stage == .muted && call.turn == 3 && call.me.isEmpty)
        call.change(.listening)
        for i in 1...9 {send("我补充第\(i)点。")}
        precondition(call.turn == 12)
        precondition(call.me.contains("第1点") && call.me.contains("第9点"))
        precondition(!pauseItem!.isHidden && pauseItem!.title.contains("静音"))
        precondition(pauseItem?.image === MenuGlyph.mute.image && standbyItem?.image === MenuGlyph.rest.image)
        precondition(descriptionItem?.image === MenuGlyph.talking.image)
        glyphs(menu,"listening")
        call.receive(["line":"12","reply":"明白了。"])
        send("喂喂");precondition(call.answered==13 && call.localCheck && call.me=="喂喂")
        await snap("ack")
        send("小K，我想问一个问题。");precondition(call.turn==14 && call.answered==13)
        call.receive(["line":"14","reply":"问吧。"]);precondition(!call.localCheck)
        call.hear(.init(text:"能把当前这段话精简一些吗？",start:t,end:t+3.75,final:true))
        t+=4
        precondition(call.timing.milliseconds==3750)
        await snap("rate")
        call.hear(.init(text:"先把语气改得轻松些，再删去重复句。",start:t,end:t+7.5,final:true))
        t+=8
        precondition(call.me.hasPrefix("能把当前") && call.timing.milliseconds==11500)
        t+=6.5
        send("我有一个新想法。")
        precondition(call.me=="我有一个新想法。")
        window.appearance=NSAppearance(named:.aqua)
        // No catalogue yet: a request to move is still answered on this Mac,
        // never passed on to the paired conversation as talk.
        let unsent=call.forwarded
        send("切到 AGY 的海港排班。")
        precondition(call.forwarded == unsent && call.showRoute && !call.routes.holding && call.me.isEmpty)
        precondition(call.routes.message.contains("还没有可选的会话"))
        send("七到AJ外的海港排班")
        precondition(call.forwarded == unsent && !call.routes.holding && call.me.isEmpty)
        call.mute()
        let directory = [CallAddress(id:"demo-1",title:"秋日市集 · 摊位报名"),
                         CallAddress(id:"demo-2",title:"海港日志 · 码头排班表"),
                         CallAddress(id:"demo-3",title:"海港日志 · 补给清单"),
                         CallAddress(id:"demo-4",title:"开源社区 · 开放日流程")]
        let catalogue=String(decoding:try! JSONEncoder().encode(directory),as:UTF8.self)
        call.receive(["catalog":catalogue,"origin":"demo-1"])
        precondition(call.routes.directory.count==4)
        call.change(.listening)
        let routeStart=call.turn
        send("切到海港那个会话。")
        precondition(call.routes.stage == .picking && call.routes.candidates.count==2)
        precondition(call.routes.narration.contains("一，") && call.routes.narration.contains("二，"))
        await snap("choices")
        send("第二个。")
        precondition(call.routes.destination?.id=="demo-3" && call.routes.stage == .proposed)
        await snap("proposal")
        send("确认。")
        precondition(call.routes.stage == .held && call.routes.currentID=="demo-1")
        await snap("held")
        call.receive(["line":"\(call.turn)","reply":"错误目标不应该显示"])
        precondition(call.reply.isEmpty)
        send("没有接通不能发送这句话。")
        precondition(call.routes.holding && call.me.isEmpty)
        send("取消")
        precondition(!call.routes.holding && call.routes.currentID=="demo-1")
        send("下一个")
        precondition(call.routes.destination?.id=="demo-2")
        send("再下一个")
        precondition(call.routes.destination?.id=="demo-3")
        send("上一个")
        precondition(call.routes.destination?.id=="demo-2")
        // A confirmed preview stays apart from the paired conversation.
        // Pointing back at that conversation, by a step or by its number,
        // does not reopen it: only an explicit way out does.
        send("确认")
        precondition(call.routes.stage == .held && call.routes.label.contains("仅预览"))
        send("上一个")
        precondition(call.routes.stage == .held && call.routes.destination?.id=="demo-2" && call.routes.message.contains("当前会话"))
        send("第一个")
        precondition(call.routes.stage == .held && call.routes.currentID=="demo-1")
        let kept=call.forwarded
        send("这句还是只留在本机。")
        precondition(call.routes.holding && call.forwarded == kept && call.me.isEmpty)
        send("切回原会话")
        precondition(!call.routes.holding)
        print("ROUTE_LOCAL",routeStart+1,call.turn)
        send("继续说刚才的需求。")
        precondition(!call.showRoute && call.me.contains("继续说"))
        let two = #"["看一下大纲","先比较两种写法"]"#
        call.receive(["line":String(call.turn),"reply":"接下来，想先看什么？","options":two])
        precondition(call.question?.options.count==2)
        precondition(call.question?.narration.contains("二，先比较两种写法")==true)
        precondition(call.question?.resolve("我选第二个吧") == .answer(1))
        precondition(call.question?.resolve("还是换个方向") == .other)
        precondition(call.question?.resolve("说第九个") != .answer(0))
        await snap("voice-choice")
        send("再念一遍")
        precondition(call.question != nil)
        send("第三个")
        precondition(call.question != nil && call.answerNote.contains("没有"))
        send("第二个")
        precondition(call.question == nil && call.answerNote.contains("比较两种写法"))
        call.receive(["line":String(call.turn),"reply":"还有要改的吗？","options":two])
        send("我想先换一个标题")
        precondition(call.question == nil && call.answerNote.isEmpty)
        // Sessions across tools, voices, echo and the locked desk: all on
        // made-up data, with no microphone, loudspeaker or permission.
        t=PreviewChecks.live(call,clock:t)
        showState(call.stage)
        precondition(lockItem?.isHidden == false && lockItem?.state == .off && restoreItem?.isHidden == true)
        await PreviewChecks.owner()
        // The voice list as it is drawn: a short question, and the voices to click.
        let voice=call.tone
        send("换个声音")
        precondition(call.tonePicker?.count == 9 && call.reply == TonePhrase.prompt && !call.showRoute)
        await snap("tones")
        call.pickTone(nil)
        precondition(call.tonePicker == nil && call.tone == voice)
        print("PASS tools, voices, echo, lock, second hearing, owner boundary")
        menuStates(menu)
        // "只听我说": its rules; the filter with its store, verifier and
        // microphone handed in; calls that go through it; then the setup
        // on this very window, from the menu row to the deletion.
        OwnerChecks.pure()
        await OwnerChecks.controller()
        if let stage=ownerStage {await ownerStates(menu,stage,snap)}
        t=max(t,OwnerChecks.clock)+5
        print("PASS owner filter: consent, enrolment, store, restart, pre-ASR gate, races, menu")
        call.standby()
        send("小K 小K，关闭麦克风。")
        precondition(call.stage == .done && call.me.isEmpty && call.reply.isEmpty)
        // Hung up: the first row says so, and what is left still has its symbol.
        precondition(descriptionItem?.image === MenuGlyph.waiting.image && pauseItem?.isHidden == true)
        precondition(endItem?.isHidden == true && readItem?.isHidden == true && quitItem?.isHidden == false)
        glyphs(menu,"ended")
        print("PASS menu symbols in every state")
        print("PASS direct continuous, hesitation, interruption, stale, standby, mute, close")
        exit(0)
    }
}

@main struct Entry {
    @MainActor static func main() {
        guard #available(macOS 26,*) else {return}
        let application = NSApplication.shared
        application.setActivationPolicy(CommandLine.arguments.contains("--synthetic") ? .prohibited : .accessory)
        let host = Host()
        application.delegate = host
        withExtendedLifetime(host) {application.run()}
    }
}
