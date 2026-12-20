import SwiftUI

/// The voice list a spoken "换个声音" opens: a small heading and up to
/// three rows of three voices, by their short names. A number is the place
/// in the list that is shown, the same number a spoken answer uses.
@available(macOS 26.0,*)
struct TonePanel:View {
    @ObservedObject var call:Conversation
    let list:[VoiceTone]
    let ink:Color
    private let columns=[GridItem](repeating:GridItem(.flexible(),spacing:6),count:3)
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                Text("选择声音").font(.system(size:16,weight:.semibold))
                Text("当前 · "+call.tone.words).font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                Button("取消"){call.pickTone(nil)}.help("不换声音")
            }
            LazyVGrid(columns:columns,alignment:.leading,spacing:6) {
                ForEach(Array(list.prefix(9).enumerated()),id:\.element) { offset,tone in
                    let current = call.tone == tone
                    Button {call.pickTone(tone)} label:{
                        HStack(spacing:6) {
                            Text(String(offset+1)).font(.system(size:12,weight:.semibold)).monospacedDigit()
                                .frame(width:20,height:20).background(ink.opacity(0.1),in:Circle()).foregroundStyle(ink)
                            Text(tone.words).font(.system(size:13,weight:.medium)).lineLimit(1)
                            Spacer(minLength:0)
                            if current {Image(systemName:"checkmark").font(.system(size:11,weight:.semibold)).foregroundStyle(ink)}
                        }
                        .padding(.horizontal,8).frame(height:32)
                        .background(current ? ink.opacity(0.13) : Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:7))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("第\(offset+1)个，"+tone.words+(current ? "，当前" : ""))
                }
            }
            Spacer(minLength:0)
            Text(list.count == VoiceTone.allCases.count ? "说「女声」「男声」、特点或序号；说「取消」不换。" : "说序号或名字；说「再念一遍」听一遍，说「取消」不换。")
                .font(.system(size:12)).foregroundStyle(ink)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
