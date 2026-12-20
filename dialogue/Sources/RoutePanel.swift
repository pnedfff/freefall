import SwiftUI

@available(macOS 26.0,*)
struct RoutePanel:View {
    @ObservedObject var call:Conversation
    let ink:Color
    private func badge(_ number:Int)->some View {
        Text(String(number)).font(.system(size:13,weight:.semibold)).monospacedDigit()
            .frame(width:22,height:22).background(ink.opacity(0.1),in:Circle()).foregroundStyle(ink)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text(call.routes.label).font(.system(size:16,weight:.semibold))
                if let scope=call.routes.scope {
                    Text(scope.label).font(.system(size:12,weight:.medium)).foregroundStyle(ink)
                }
                Spacer()
                Text("本机预览 · 不转发").foregroundStyle(.secondary).font(.system(size:12))
            }
            if call.routes.stage == .tools {
                Text(call.routes.message).foregroundStyle(.secondary).font(.system(size:13))
                VStack(spacing:4) {
                    ForEach(Array(SessionTool.allCases.enumerated()),id:\.element) { offset,tool in
                        Button {call.chooseRoute("第\(offset+1)个")} label:{
                            HStack(spacing:9) {
                                badge(offset+1)
                                Text(tool.label).font(.system(size:14,weight:.medium))
                                Spacer(minLength:0)
                                Text(call.routes.summary(tool)).font(.system(size:12)).foregroundStyle(.secondary)
                            }.frame(height:29).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Spacer(minLength:0)
            } else if call.routes.stage == .picking {
                Text(call.routes.message).foregroundStyle(.secondary).font(.system(size:13))
                ScrollView {
                    VStack(spacing:4) {
                        ForEach(Array(call.routes.candidates.enumerated()),id:\.element.key) { offset,address in
                            Button {call.chooseRoute("第\(offset+1)个")} label:{
                                HStack(spacing:9) {
                                    badge(offset+1)
                                    // Only where tools are mixed in one list. Inside one
                                    // tool the heading already names it.
                                    if call.routes.tagged {
                                        Text(address.tool.label).font(.system(size:11,weight:.medium)).foregroundStyle(ink)
                                    }
                                    Text(verbatim:address.title).font(.system(size:14,weight:.medium))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength:0)
                                    if call.routes.currentKey == address.key {Text("当前").font(.system(size:12)).foregroundStyle(.secondary)}
                                    else {Image(systemName:"chevron.right").font(.system(size:11)).foregroundStyle(.tertiary)}
                                }.frame(height:29).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize)
            } else if let value=call.routes.destination {
                if call.routes.tagged {
                    Text(value.tool.label).font(.system(size:12,weight:.medium)).foregroundStyle(ink)
                }
                Text(verbatim:value.title).lineLimit(2).font(.system(size:18,weight:.medium))
                Text(call.routes.stage == .held ? "没有切换，也没有发送。现在说的话只留在本机；说「取消」回到原会话。" : "说「确认」核对选择，或说「取消」回到当前会话。")
                    .foregroundStyle(.secondary).font(.system(size:14)).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
            } else {
                Text(call.routes.message).font(.system(size:17,weight:.medium))
                Spacer(minLength:0)
            }
            HStack {
                if call.routes.holding {Button(call.routes.stage == .held ? "回到原会话" : "取消"){call.chooseRoute("取消")}}
                if call.routes.stage == .proposed {Button("确认预览"){call.chooseRoute("确认")}.buttonStyle(.borderedProminent).tint(ink)}
                if call.routes.stage == .picking && !call.routes.candidates.isEmpty {Button("再听一遍"){call.chooseRoute("再念一遍")}}
                if !call.routes.directory.isEmpty && call.routes.stage != .tools && (call.routes.stage != .picking || call.routes.candidates.isEmpty) {Button("查看会话"){call.chooseRoute("列出会话")}}
                if call.routes.mixed && call.routes.stage != .tools {Button("切换工具"){call.chooseRoute("切换工具")}}
                Spacer(minLength:4)
                if call.routes.stage == .picking {Text("说「第二个」就能选").font(.system(size:12)).foregroundStyle(ink)}
                else if call.routes.stage == .tools {Text("说工具名就能选").font(.system(size:12)).foregroundStyle(ink)}
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
