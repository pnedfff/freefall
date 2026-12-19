import FreefallCore
import FreefallKit
import SwiftUI

private typealias P = Theme.Palette

/// The stage is entirely illustrative. Only the controls outside the little
/// window send requests; the pointer here is a mark, never an input event.
struct PracticeStage: View {
    @ObservedObject var desktop: SampleDesktop
    let text: String
    let playing: Bool
    let paused: Bool
    let hasTrail: Bool
    let returning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The runner clears old handles immediately. Keep only the completed
    /// label visible on its own sample window until the next one comes forward.
    private var visibleMark: String {
        if returning, desktop.front == desktop.markedApp { return desktop.marks.last ?? "" }
        return desktop.highlight
    }

    var body: some View {
        ZStack {
            Theme.Gradient.altitude
            Circle().fill(.white.opacity(0.14)).frame(width: 440, height: 440)
                .offset(x: -250, y: -140)
            Circle().stroke(.white.opacity(0.22), lineWidth: 1).frame(width: 500, height: 500)
                .offset(x: 270, y: 158)
            VStack(spacing: 16) {
                window
                    .id(desktop.front.pid)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                caption
            }
            .padding(.horizontal, 34)
        }
        .frame(height: hasTrail ? 251 : 305)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(P.hairline, lineWidth: 0.5))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: desktop.front)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visibleMark)
        .allowsHitTesting(false)
    }

    private var window: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                HStack(spacing: 6) {
                    ForEach([Color(red: 1, green: 0.38, blue: 0.34),
                             Color(red: 1, green: 0.74, blue: 0.25),
                             Color(red: 0.18, green: 0.76, blue: 0.34)], id: \.self) { color in
                        Circle().fill(color).frame(width: 9, height: 9)
                    }
                    Spacer()
                }
                Text("模拟" + desktop.front.name).font(Theme.Typography.label).foregroundStyle(P.ink2)
            }
            .frame(height: 32).padding(.horizontal, 13)
            .background(P.surfaceSunken)
            Divider()
            Group {
                switch desktop.front {
                case SampleDesktop.calendar: calendar
                case SampleDesktop.notes: notes
                case SampleDesktop.editor: editor
                default: browser
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(height: 157)
        .background(P.surface, in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.3), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.12), radius: 15, y: 8)
        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
        .accessibilityElement(children: .combine)
    }

    private var caption: some View {
        HStack(spacing: 9) {
            Image(systemName: paused ? "pause.fill" : playing ? "waveform" : "text.quote")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(playing ? Color.orange : .white.opacity(0.72))
            Text(text).font(.system(size: 14, weight: .medium))
                .lineLimit(1).truncationMode(.head)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 16).frame(height: 36)
        .background(P.stratos.opacity(0.86), in: Capsule())
        .accessibilityLabel((playing ? "模拟转写：" : "指令：") + text)
    }

    private func control(_ title: String) -> some View {
        let active = visibleMark == title
        let pressed = desktop.pressed == title
        return Text(title).font(Theme.Typography.label).foregroundStyle(active ? P.canopyDeep : P.ink2)
            .padding(.horizontal, 13).frame(height: 27)
            .background(active ? P.canopySoft : P.surfaceSunken, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7).stroke(active ? P.canopy : .clear, lineWidth: 1.5)
            }
            .overlay(alignment: .bottomTrailing) {
                if active {
                    ZStack {
                        DropShape().fill(Theme.Gradient.body(for: .working))
                        DropShape().stroke(.white, lineWidth: 1.5)
                    }
                    .frame(width: 26, height: 26)
                    .shadow(color: P.canopy.opacity(0.3), radius: 3, y: 2)
                    .offset(x: 15, y: 15).accessibilityHidden(true)
                }
            }
            .accessibilityValue(pressed ? "已点击" : active ? "已定位" : "")
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 19) {
                ForEach(SampleDesktop.tabs, id: \.self) { title in
                    Text(title).font(Theme.Typography.label)
                        .foregroundStyle(desktop.tab == title ? P.canopyDeep : P.ink2)
                        .frame(height: 26)
                        .overlay(alignment: .bottom) {
                            if desktop.tab == title { Capsule().fill(P.canopy).frame(height: 2) }
                        }
                }
                Spacer()
                control("搜索")
            }
            if desktop.pressed == "搜索" {
                Label("输入关键词…", systemImage: "magnifyingglass")
                    .foregroundStyle(P.ink2).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9).background(P.surfaceSunken, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(P.sky, lineWidth: 1))
            } else if desktop.lower {
                line(icon: "clock", title: "下个里程碑", detail: "周五 · 核对最终交付日期", color: P.sky)
            } else if desktop.tab == SampleDesktop.tabs[0] {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本周碰头会").font(Theme.Typography.title)
                    HStack(spacing: 8) {
                        Text(SampleDesktop.selection).font(.system(size: 14))
                            .padding(.horizontal, 3).padding(.vertical, 1).background(P.sky.opacity(0.23))
                        Text("已选中").font(Theme.Typography.callout).foregroundStyle(P.ink2)
                    }
                }
            } else if desktop.tab == "项目看板" {
                line(icon: "checkmark.circle.fill", title: "初稿已完成", detail: "等待团队复核 · 下滑查看交付日期", color: P.landed)
            } else {
                line(icon: "doc.text", title: "本周进展", detail: "完成原型和第一轮测试", color: P.sky)
            }
        }
    }

    private var calendar: some View {
        let tomorrow = visibleMark == "明天"
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("本周日程").font(Theme.Typography.title)
                Spacer()
                control("今天")
                control("明天")
            }
            HStack(spacing: 13) {
                RoundedRectangle(cornerRadius: 2).fill(tomorrow ? P.canopy : P.sky).frame(width: 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tomorrow ? "设计讨论" : "初稿评审").font(Theme.Typography.headline)
                    Text(tomorrow ? "明天   10:00 – 10:30" : "今天   15:00 – 15:30")
                        .font(Theme.Typography.callout.monospacedDigit()).foregroundStyle(P.ink2)
                }
                Spacer()
                Image(systemName: "calendar").foregroundStyle(tomorrow ? P.canopy : P.sky)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background((tomorrow ? P.canopy : P.sky).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("练习笔记", systemImage: "note.text").font(Theme.Typography.title)
            HStack(spacing: 7) {
                if desktop.written.isEmpty {
                    Rectangle().fill(P.hold).frame(width: 2, height: 19)
                    Text("等待确认后填入…").foregroundStyle(P.ink2)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.landed)
                    Text(desktop.written).font(.system(size: 14)).lineLimit(2)
                }
                Spacer()
            }
            .padding(12).background(P.hold.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("工作区", systemImage: "chevron.left.forwardslash.chevron.right").font(Theme.Typography.title)
                Spacer()
                control("项目")
            }
            line(icon: "folder.fill", title: "蓝鲸计划", detail: "已用简称 AGY 切到模拟应用", color: P.sky)
        }
    }

    private func line(icon: String, title: String, detail: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 22, weight: .medium)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(Theme.Typography.headline)
                Text(detail).font(Theme.Typography.callout).foregroundStyle(P.ink2)
            }
        }
    }
}
