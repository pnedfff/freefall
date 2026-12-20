import SwiftUI

/// The setup of "只听我说", inside the call window. It says what will be
/// kept before anything is asked for, opens the microphone only after
/// "开始登记", stores only after "保存并启用", and can always be left: the
/// footer's "返回对话" throws away whatever was not saved. Each step has
/// one action of its own at most.
@available(macOS 26.0,*)
struct OwnerPanel:View {
    @ObservedObject var call:Conversation
    @ObservedObject var owner:OwnerFilter
    let ink:Color

    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:7) {
                switch owner.setup {
                case .notice: notice
                case .preparing: waiting("正在准备，麦克风还没有打开…")
                case .reading(let index): speaking(index,judging:false)
                case .judging(let index): speaking(index,judging:true)
                case .review: review
                case .saving: waiting("正在写入这台 Mac 的钥匙串…")
                case .done(let words): finished(words)
                case .failed(let words): failed(words)
                case .manage: manage
                case .confirmDelete: confirm
                case nil: EmptyView()
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }

    private func heading(_ words:String)->some View {
        Text(words).font(.system(size:16,weight:.semibold))
    }
    private func line(_ words:String)->some View {
        Text(words).font(.system(size:13)).lineSpacing(2).foregroundStyle(.secondary)
            .fixedSize(horizontal:false,vertical:true)
    }

    /// Before anything is collected: how to do it, what starts the
    /// microphone, what is kept, and what this is not.
    @ViewBuilder private var notice:some View {
        Text("在安静的地方，只有你一个人说话。自然说三句，每句约 4 到 6 秒，句间停一秒。下面的例句不用照读。")
            .font(.system(size:14,weight:.medium)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        line("点「开始登记」才开麦。保存后只在这台 Mac 的钥匙串里留一个声音特征，不存录音，不转写登记内容，可随时暂停或删除。")
        line("启用后只把像你的声音转成文字发给当前对话。两人同时说话，旁人的声音也可能混进来。这是筛选，不是身份验证。")
        if !owner.hint.isEmpty {Text(owner.hint).font(.system(size:13)).foregroundStyle(.orange)}
        Button("开始登记"){Task {await call.beginOwnerEnrolment()}}
            .buttonStyle(.borderedProminent).tint(ink).padding(.top,2)
            .help("打开麦克风，只用于这次登记")
    }

    private func waiting(_ words:String)->some View {
        HStack(spacing:10) {
            ProgressView().controlSize(.small)
            Text(words).font(.system(size:14)).foregroundStyle(.secondary)
        }.padding(.top,18)
    }

    /// One sentence at a time, said freely. It moves on by itself: there
    /// is nothing to click between sentences.
    @ViewBuilder private func speaking(_ index:Int,judging:Bool)->some View {
        let place=min(max(index,0),OwnerFilter.prompts.count-1)
        HStack(spacing:8) {
            heading("第 \(place+1) 句：随便说一句话")
            Spacer()
            ForEach(0..<3,id:\.self) { slot in
                Circle().fill(slot < owner.taken ? ink : Color.primary.opacity(0.14)).frame(width:9,height:9)
            }
            Text("\(owner.taken)/3").font(.system(size:12)).monospacedDigit().foregroundStyle(.secondary)
        }.accessibilityElement(children:.combine).accessibilityLabel("第 \(place+1) 句，已完成 \(owner.taken) 句，共 3 句")
        HStack(spacing:8) {
            if judging {
                ProgressView().controlSize(.small)
                Text("正在核对这一句…").font(.system(size:14)).foregroundStyle(.secondary)
            } else {
                Capsule().fill(Color.primary.opacity(0.1)).frame(width:120,height:5)
                    .overlay(alignment:.leading) {
                        Capsule().fill(ink).frame(width:120*min(1,max(0.04,owner.level)),height:5)
                    }.accessibilityHidden(true)
                Text("说 4 到 6 秒，停一秒，会自动进入下一句。").font(.system(size:14))
            }
        }.padding(.vertical,3)
        if !owner.hint.isEmpty {Text(owner.hint).font(.system(size:13)).foregroundStyle(ink)}
        line("想不到说什么，可以参考（不用照读）："+OwnerFilter.prompts[place])
        line("已试 \(owner.used)/\(OwnerFilter.attempts) 次：说完一整句算一次，被停顿切开的短片段合起来只算一次。不保存录音。")
    }

    /// Three clips are in. Nothing is stored yet, and storing stays a
    /// click of its own.
    @ViewBuilder private var review:some View {
        heading("三句都好了")
        line("麦克风已经关闭，现在还什么都没有保存。点「保存并启用」才会把声音特征存进这台 Mac 的钥匙串；点「返回对话」就丢弃这次登记。")
        Button("保存并启用"){Task {await owner.save()}}.buttonStyle(.borderedProminent).tint(ink).padding(.top,2)
    }

    /// Saved or deleted. After a save, one way straight into a call; the
    /// call is still started by this click, never by itself.
    @ViewBuilder private func finished(_ words:String)->some View {
        heading("好了")
        Text(words).font(.system(size:14)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
        if owner.protecting {
            line("待命时请连着说「小K小K，能听见我说话吗？」两人同时说话，旁人的声音也可能混进来。")
            if call.canBegin {
                Button {call.connectAfterSetup()} label:{
                    Label("接通对话",systemImage:"phone.fill").padding(.horizontal,6)
                }.buttonStyle(.borderedProminent).tint(ink).controlSize(.large).padding(.top,2)
                    .help("关闭设置并接通。只有像你的声音才会转成文字")
            }
        }
    }

    @ViewBuilder private func failed(_ words:String)->some View {
        heading("没有完成")
        Text(words).font(.system(size:14)).lineSpacing(3).foregroundStyle(.orange)
            .fixedSize(horizontal:false,vertical:true)
        Button("再来一次"){call.closeOwnerSetup();call.openOwnerSetup()}.padding(.top,2)
    }

    /// A record exists, or should: its state and what can be done with it.
    @ViewBuilder private var manage:some View {
        heading("只听我说")
        switch owner.standing {
        case .on:
            line("已开。只把像你的声音转成文字；两人同时说话，旁人的声音也可能混进来。待命时请连着说「小K小K，能听见我说话吗？」")
        case .paused:
            line("筛选已暂停。现在按普通方式听所有人；保存的声音特征还在这台 Mac 的钥匙串里。")
        case .blocked:
            Text(owner.trouble+"为了不把别人的话转成文字，接通时不会开麦。")
                .font(.system(size:13)).lineSpacing(2).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            line("可以再读一次、重新登记，或删除记录恢复普通聆听。")
        case .checking:
            line("正在读取这台 Mac 上的设置…")
        case .none:
            line("还没有登记。")
        }
        if !owner.hint.isEmpty {Text(owner.hint).font(.system(size:13)).foregroundStyle(ink)}
        HStack {
            if owner.standing == .on {Button("暂停筛选"){Task {await owner.enable(false)}}}
            if owner.standing == .paused {Button("恢复筛选"){Task {await owner.enable(true)}}.buttonStyle(.borderedProminent).tint(ink)}
            if owner.standing == .blocked {Button("重试"){Task {await owner.retry()}}.buttonStyle(.borderedProminent).tint(ink)}
            if owner.standing != .checking {
                Button(owner.standing == .none ? "开始登记…" : "重新登记"){owner.reenrol()}.help("原来的记录保留到新的保存成功为止")
                if owner.standing != .none {Button("删除…"){owner.askDelete()}.help("删除这台 Mac 上保存的声音特征")}
            }
        }.padding(.top,2).disabled(owner.working)
        line("这是筛选，不是身份验证。")
    }

    @ViewBuilder private var confirm:some View {
        heading("删除保存的声音特征？")
        line("只删除随声·对话在这台 Mac 钥匙串里的这一条记录。确认删除后才恢复为普通聆听；以后想用需要重新登记。")
        HStack {
            Button("删除",role:.destructive){Task {await owner.delete()}}
            Button("保留"){owner.keep()}.keyboardShortcut(.cancelAction)
        }.padding(.top,2)
    }
}
