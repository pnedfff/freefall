import AppKit
import SwiftUI

@available(macOS 26.0,*)
struct ConversationView: View {
    @ObservedObject var call: Conversation
    @Environment(\.colorScheme) var color
    private var ink: Color {color == .dark ? Color(red:0.41,green:0.82,blue:0.91) : Color(red:0.01,green:0.37,blue:0.44)}
    /// "只听我说" as a labelled button in the footer, beside "接通对话".
    private var ownerEntry: Bool { call.canBegin && !call.guarded && call.owner.setup == nil }
    private var ownerLabel: String {
        switch call.owner.standing {
        case .on: return "只听我说 · 已开"
        case .paused: return "筛选已暂停"
        case .blocked: return "只听我说 · 需处理"
        case .none, .checking: return "只听我说"
        }
    }
    private var title: String {
        // The enrolment's microphone is open: say so, whatever the call is doing.
        if call.owner.capturing { return "登记中" }
        // The setup is on the screen: nothing is being heard or transcribed.
        if call.owner.setup != nil { return "设置中 · 麦克风已关" }
        switch call.stage {
        case .ready: return "麦克风已关"
        case .warming: return "准备中"
        case .connecting: return "正在连接"
        case .standby: return call.guarded ? "受限待命" : "本机待命"
        case .listening: return call.speaking ? "正在回复" : call.checking ? "本机复听中" : call.turn > call.answered && call.partial.isEmpty ? "在听 · 思考中" : call.guarded ? "正在听 · 仅对话" : call.owner.protecting ? "正在听 · 只听我" : "正在听"
        case .muted: return "已静音"
        case .done: return "已挂断"
        case .offline: return "未接通"
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) {
                Image(nsImage:DialMark.symbol(39,template:false)).resizable().frame(width:39,height:39)
                    .padding(.leading,-4)
                Text("随声").font(.system(size:18,weight:.semibold))
                Image(systemName:"link").foregroundStyle(.tertiary).font(.system(size:13))
                Text(call.routes.current?.tool.label ?? "对话").font(.system(size:16,weight:.medium))
                Spacer()
                if call.stage == .listening && !call.guarded && !call.routes.directory.isEmpty {
                    Button {call.chooseRoute("列出会话")} label:{Image(systemName:"arrow.left.arrow.right")}
                        .buttonStyle(.plain).foregroundStyle(ink).help("按标题预览会话；也可说「切换会话」")
                }
                // "只听我说" as a small symbol, only where the labelled button
                // in the footer is not on the screen: during a call, and
                // after one has ended.
                if !ownerEntry && call.owner.setup == nil {
                    Button {call.openOwnerSetup()} label:{
                        Image(systemName:call.owner.protecting ? "person.crop.circle.badge.checkmark" :
                                call.owner.standing == .blocked ? "person.crop.circle.badge.exclamationmark" : "person.crop.circle")
                    }.buttonStyle(.plain).foregroundStyle(call.owner.standing == .blocked ? Color.orange : call.owner.protecting ? ink : Color.secondary)
                        .help(call.owner.protecting ? "只听我说：已开。点开会先静音，可暂停、重新登记或删除" :
                                call.owner.standing == .blocked ? "只听我说：需要处理，现在不会开麦" : "只听我说：只把像你的声音转成文字。点开会先静音")
                        .accessibilityLabel(ownerLabel)
                }
                if !call.ended {
                    Menu {
                        ForEach(VoiceTone.allCases) { tone in
                            Button {call.choose(tone)} label:{
                                if call.tone==tone {Label(tone.title,systemImage:"checkmark")} else {Text(tone.title)}
                            }
                        }
                    } label: {
                        Text(call.voiceState == .failed ? "仅文字 · 朗读不可用" : call.voiceState == .preparing ? "声音准备中" : call.tone.short)
                    }.menuStyle(.borderlessButton).fixedSize().help("切换回复声音，不用挂断。也可以说「换成沉稳男声」或「换个声音」")
                }
                HStack(spacing:6) {
                    Circle().fill(call.owner.capturing || call.stage == .listening ? Color.green : call.stage == .standby ? Color.orange : Color.secondary)
                        .frame(width:7,height:7).scaleEffect(1+min(0.6,call.owner.capturing ? call.owner.level : call.level))
                    Text(title).font(.system(size:13,weight:.medium))
                }.foregroundStyle(.secondary)
            }
            .padding(.bottom,16)
            Group {
                if call.owner.setup != nil {
                    // The setup takes the whole area: no transcript, no
                    // list and no reply beside it while it is open.
                    OwnerPanel(call:call,owner:call.owner,ink:ink)
                } else if call.stage == .listening && call.showRoute && !call.checking {
                    RoutePanel(call:call,ink:ink)
                } else if call.stage == .listening, !call.guarded, let list=call.tonePicker {
                    TonePanel(call:call,list:list,ink:ink)
                } else if call.connected && call.stage == .listening && (!call.me.isEmpty || !call.partial.isEmpty) {
                    transcript
                } else {
                    opening
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading)
            Divider().padding(.top,16)
            HStack(spacing:12) {
                if call.owner.setup != nil {
                    // One way out, always: it throws away whatever was being collected.
                    Text(call.owner.capturing ? "麦克风：只用于这次登记" : "麦克风：已关闭").font(.system(size:12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("返回对话"){call.closeOwnerSetup()}.controlSize(.large)
                        .help("关闭设置。没有保存的内容都会丢弃")
                } else if call.ended {
                    if let guide = Bundle.main.url(forResource: "QuickStart", withExtension: "txt") {
                        Button("查看连接步骤") { NSWorkspace.shared.open(guide) }
                            .controlSize(.large).foregroundStyle(ink)
                    }
                    Spacer()
                    Button("收起到菜单栏"){NSApp.keyWindow?.orderOut(nil)}.controlSize(.large).keyboardShortcut(.defaultAction)
                } else {
                    Button {call.toggleReading()} label: {
                        Label(call.voiceState == .failed ? "重试朗读" : call.readAloud ? "朗读开" : "朗读关",systemImage:call.readAloud ? "speaker.wave.2.fill":"speaker.slash.fill")
                            .font(.system(size:13,weight:.medium)).frame(height:30)
                    }.buttonStyle(.plain).foregroundStyle(call.readAloud ? ink : .secondary)
                        .help(call.readAloud ? "只显示文字，不再朗读" : "按当前音量朗读回复")
                    Spacer()
                    if call.guarded {
                        // A click at the unlocked desk, never a spoken word.
                        Button("解锁确认"){call.confirmDesk(protectedDataAvailable:NSApp.isProtectedDataAvailable)}
                            .controlSize(.large).disabled(!call.deskOpen)
                            .help("由你确认本人已回到解锁的电脑，恢复会话切换和音色设置。系统信号不能代替这次确认。不会重新打开麦克风。")
                    }
                    if call.connected {
                        if call.stage == .listening {
                            if call.speaking {Button("打断"){call.interrupt()}.controlSize(.large)}
                            else {Button("待命"){call.standby()}.controlSize(.large).help("只在本机听唤醒词「小K小K」")}
                        } else {Button("继续"){call.resume()}.controlSize(.large)}
                        Button {call.mute()} label:{Label("静音",systemImage:"mic.slash")}.controlSize(.large)
                            .help("关闭麦克风，点继续对话后再打开")
                        end
                    } else if call.canBegin {
                        if ownerEntry {
                            Button {call.openOwnerSetup()} label:{
                                if call.owner.protecting {Label("只听我说",systemImage:"checkmark")}
                                else if call.owner.standing == .blocked {Label("只听我说",systemImage:"exclamationmark.triangle")}
                                else {Text(call.owner.standing == .paused ? "筛选已暂停" : "只听我说")}
                            }.controlSize(.large).accessibilityLabel(ownerLabel)
                                .help(call.owner.standing == .blocked ? "需要处理：现在接通不会开麦" : "只把像你的声音转成文字。先说三句话登记，可随时暂停或删除；这是筛选，不是身份验证")
                        }
                        if call.stage == .muted {end}
                        Button {call.start()} label: {
                            Label(call.stage == .muted ? "继续对话" : "接通对话",systemImage:"phone.fill")
                                .padding(.horizontal,6).font(.system(size:14,weight:.medium))
                        }.buttonStyle(.borderedProminent).tint(ink).controlSize(.large).keyboardShortcut(.defaultAction)
                    } else { ProgressView().controlSize(.small) }
                }
            }.padding(.top,14).frame(height:50)
        }
        .padding(.horizontal,22).padding(.top,16).padding(.bottom,18)
        .frame(width:476,height:348,alignment:.topLeading)
        .background(Color(nsColor:.windowBackgroundColor))
        .onExitCommand {call.closeOwnerSetup();call.mute(); NSApp.keyWindow?.orderOut(nil)}
    }
    private var end: some View {
        Button {call.finish()} label: {Label("挂断",systemImage:"phone.down.fill").padding(.horizontal,1)}
            .controlSize(.large).buttonStyle(.borderedProminent).tint(.red)
            .help("挂断本次会话，保留菜单栏图标")
    }
    @ViewBuilder private var opening:some View {
        VStack(alignment:.leading,spacing:12) {
            if call.ended {
                Text(call.stage == .offline ? "先连接编程会话" : "通话已结束").font(.system(size:21,weight:.semibold))
                Text(call.notice).foregroundStyle(.secondary)
            } else if call.stage == .muted {
                Text("麦克风已关闭").font(.system(size:21,weight:.semibold))
                Text(call.notice.isEmpty ? "这段时间我听不到你。继续对话后，接着刚才的想法说就好。" : call.notice).foregroundStyle(.secondary)
            } else if call.stage == .standby {
                Text("叫「小K小K」继续对话").font(.system(size:21,weight:.semibold))
                Text(call.guarded ? "收到系统的熄屏或锁定信号，现在只在本机听唤醒词。唤醒后只能普通对话：不读、不切换会话，也不改设置。回到电脑后点「解锁确认」恢复。"
                     : "连叫两次，中间可以稍停。只叫一次不会接通。待命时只在本机听，点静音才会关麦。").foregroundStyle(.secondary)
                if call.owner.protecting {
                    Text("「只听我说」开着：请连着说「小K小K，能听见我说话吗？」单独一声太短，会被忽略。")
                        .font(.system(size:13)).foregroundStyle(.secondary)
                }
            } else if call.stage == .listening {
                HStack(spacing:4) {
                    ForEach(0..<21,id:\.self) { i in
                        Capsule().fill(ink.opacity(0.54 + 0.4 * Double(i%3)/2))
                            .frame(width:3,height:6 + (0.16 + min(CGFloat(call.level)*2,1))*CGFloat(5+(i*23)%34))
                    }
                }.frame(height:36).accessibilityHidden(true)
                Text("在听，直接说吧。").font(.system(size:21,weight:.semibold))
                Text("不用唤醒。改主意了就接着说，我在说话时也能打断。").foregroundStyle(.secondary)
                if call.owner.protecting {
                    // The filter is on: say so, and say what was turned away.
                    Text(call.ownerNote.isEmpty ? "「只听我说」开着：只有像你的声音才会转成文字，说完一句才出字。请说完整的句子，一秒以上。" : call.ownerNote)
                        .font(.system(size:13)).foregroundStyle(call.ownerNote.isEmpty ? Color.secondary : Color.orange)
                } else {
                    Text("通话中的语音会转成文字，发给当前桥接终端。")
                        .font(.system(size:13)).foregroundStyle(.secondary)
                }
            } else {
                Text("像打电话一样聊代码").font(.system(size:23,weight:.semibold))
                Text("一次接通，连续说。你可以随时补充、改口，\n也可以打断我的回答。")
                    .font(.system(size:16)).lineSpacing(4)
                if call.notice.isEmpty {
                    Text("通话中的转写会发给启动桥接的终端或编程会话。\n只讨论，不操作电脑。关窗口会静音，仍留在菜单栏。")
                        .font(.system(size:13)).foregroundStyle(.secondary).lineSpacing(3)
                } else {Text(call.notice).font(.system(size:13,weight:.medium)).foregroundStyle(.orange)}
            }
        }.font(.system(size:15)).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
    }
    private var transcript:some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment:.leading,spacing:7) {
                    HStack(spacing:7) {
                        Text("你").font(.system(size:13,weight:.semibold))
                        Text(call.partial.isEmpty ? (call.checking ? "本机复听中 · 未发送" : call.source) : "正在转写").font(.system(size:12))
                        if call.partial.isEmpty,!call.checking,let rate=call.timing.rate {
                            Spacer()
                            Text(rate).font(.system(size:12)).monospacedDigit().help("这段中文从第一字到最后一字，含句中停顿。")
                        }
                    }.foregroundStyle(.secondary)
                    Text(verbatim:call.partial.isEmpty ? call.me : call.partial)
                        .font(.system(size:16)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading)
                    if call.owner.protecting, !call.ownerNote.isEmpty {
                        Text(call.ownerNote).font(.system(size:12)).foregroundStyle(.orange)
                    }
                    if call.checking {
                        // The sentence that is waiting comes first: no reply
                        // and no question from an earlier turn beside it.
                        Text("随声 · 本机").font(.system(size:13,weight:.semibold)).foregroundStyle(ink).padding(.top,7)
                        Text("像是要切换会话，有一处没听清。正在本机再听一遍，这句没有发送。")
                            .font(.system(size:15,weight:.medium)).lineSpacing(3)
                            .fixedSize(horizontal:false,vertical:true)
                    } else if !call.reply.isEmpty {
                        HStack(spacing:6) {
                            Text(call.localCheck ? "随声 · 本机" : call.routes.current?.tool.label ?? "对话").font(.system(size:13,weight:.semibold))
                            if call.turn > call.answered || !call.partial.isEmpty {Text("上一条").font(.system(size:12))}
                        }.foregroundStyle(ink).padding(.top,7)
                        Text(verbatim:call.reply).font(.system(size:17,weight:.medium)).lineSpacing(3)
                            .fixedSize(horizontal:false,vertical:true)
                        if let q=call.question {
                            ForEach(Array(q.options.enumerated()),id:\.offset) { entry in
                                HStack(spacing:8) {
                                    Text(String(entry.offset+1)).monospacedDigit().foregroundStyle(ink)
                                        .frame(width:21,height:21).background(ink.opacity(0.095),in:Circle())
                                    Text(verbatim:entry.element)
                                }.font(.system(size:14))
                            }
                            Text("说第几个就行，也可以直接说你的想法。").font(.system(size:12)).foregroundStyle(.secondary)
                        }
                        if !call.answerNote.isEmpty {
                            Text(verbatim:call.answerNote).font(.system(size:14,weight:.medium)).foregroundStyle(ink)
                        }
                    } else if call.turn > call.answered {
                        Text("已发给当前会话，你可以接着说…").foregroundStyle(ink).padding(.top,8)
                    }
                    Color.clear.frame(height:1).id("tail")
                }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            }.scrollBounceBehavior(.basedOnSize)
            .onChange(of:call.reply){_,_ in proxy.scrollTo("tail",anchor:.bottom)}
            .onChange(of:call.turn){_,_ in proxy.scrollTo("tail",anchor:.bottom)}
        }
    }
}
