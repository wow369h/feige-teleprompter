import SwiftUI
import UIKit

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TeleprompterView: View {
    let script: Script

    @Environment(\.dismiss) private var dismiss

    @AppStorage("tp.fontSize") private var fontSize: Double = 46
    @AppStorage("tp.lineSpacing") private var lineSpacing: Double = 18
    @AppStorage("tp.speed") private var speed: Double = 26
    @AppStorage("tp.mirrored") private var mirrored: Bool = false
    @AppStorage("tp.follow") private var follow: Bool = false
    @AppStorage("pip.backdrop") private var backdropRaw: Int = 0

    @StateObject private var follower = SpeechFollower()
    @ObservedObject private var pip = PiPPrompter.shared

    @State private var offset: CGFloat = 0
    @State private var playing: Bool = false
    @State private var showPanel: Bool = false
    @State private var contentHeight: CGFloat = 0
    @State private var viewHeight: CGFloat = 0
    @State private var dragBase: CGFloat? = nil
    @State private var lastTick: Date = Date()
    @State private var richText: NSAttributedString? = nil
    @State private var timer = Timer.publish(every: 0.03, on: .main, in: .common).autoconnect()

    private var maxOffset: CGFloat {
        max(0, contentHeight - viewHeight * 0.25)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    content
                        .padding(.horizontal, 22)
                        .background(
                            GeometryReader { inner in
                                Color.clear.preference(key: HeightKey.self, value: inner.size.height)
                            }
                        )
                        .padding(.top, viewHeight * 0.34)
                        .offset(y: -offset)
                        .scaleEffect(x: mirrored ? -1 : 1, y: 1, anchor: .center)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture { togglePlay() }
                .gesture(
                    DragGesture(minimumDistance: 14)
                        .onChanged { value in
                            if dragBase == nil { dragBase = offset }
                            offset = clamp((dragBase ?? 0) - value.translation.height)
                        }
                        .onEnded { _ in dragBase = nil }
                )
            }
            .overlay(alignment: .topTrailing) { settingsButton }
            .overlay(alignment: .center) { pauseBadge }
            .overlay(alignment: .bottom) { footer }
            .overlay(alignment: .bottomTrailing) {
                PiPHostView(layer: pip.displayLayer)
                    .frame(width: 132, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .opacity(pip.active || pip.starting ? 1 : 0.001)
                    .padding(.trailing, 16)
                    .padding(.bottom, 56)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .top) {
                if !pip.message.isEmpty {
                    Text(pip.message)
                        .font(.system(size: 13))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.65)))
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                }
            }
            .onAppear { viewHeight = geo.size.height }
            .onChange(of: geo.size) { newSize in viewHeight = newSize.height }
        }
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(.hidden)
        .onPreferenceChange(HeightKey.self) { value in
            if value > 0 { contentHeight = value }
        }
        .onReceive(timer) { now in tick(now) }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            rebuildRichText()
            follower.load(script.text)
            if follow { follower.start(script.text) }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            follower.stop()
            pip.stop()
        }
        .onChange(of: follow) { isOn in
            if isOn {
                follower.sharesAudioSession = pip.active
                follower.start(script.text)
            } else {
                follower.stop()
                follower.sharesAudioSession = false
                pip.voiceMode = false
            }
        }
        .onChange(of: fontSize) { _ in rebuildRichText() }
        .onChange(of: lineSpacing) { _ in rebuildRichText() }
        .onChange(of: backdropRaw) { _ in
            pip.backdrop = currentBackdrop
            if pip.active {
                pip.updateAttributed(prompterAttributed())
            }
        }
        .sheet(isPresented: $showPanel) {
            panel.presentationDetents([.height(400), .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 正文

    /// Word 导入的稿件走富文本（保留颜色 / 加粗 / 底色），纯文本稿走原来的白字
    @ViewBuilder
    private var content: some View {
        if let rich = richText {
            RichTextRender(attributed: rich)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: CGFloat(lineSpacing)) {
                ForEach(Array(script.lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: CGFloat(fontSize), weight: .semibold))
                        .foregroundColor(.white)
                        .lineSpacing(CGFloat(lineSpacing) * 0.4)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func rebuildRichText() {
        guard let runs = script.runs, !runs.isEmpty else {
            richText = nil
            return
        }
        richText = RichTextBuilder.build(runs: runs,
                                         fontSize: CGFloat(fontSize),
                                         lineSpacing: CGFloat(lineSpacing),
                                         invertDark: true)
    }

    /// 悬浮窗用的富文本（窗口小，字号按 0.72 缩一档）
    private func prompterAttributed() -> NSAttributedString {
        let size = CGFloat(fontSize) * 0.72
        let darkBg = currentBackdrop.needsLightText
        if let runs = script.runs, !runs.isEmpty {
            return RichTextBuilder.build(runs: runs,
                                         fontSize: size,
                                         lineSpacing: CGFloat(lineSpacing),
                                         invertDark: darkBg)
        }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = CGFloat(lineSpacing) * 0.4
        return NSAttributedString(string: script.text, attributes: [
            .font: UIFont.systemFont(ofSize: size, weight: .semibold),
            .foregroundColor: darkBg ? UIColor.white : UIColor.black,
            .paragraphStyle: para
        ])
    }

    private var currentBackdrop: PipBackdrop {
        PipBackdrop(rawValue: backdropRaw) ?? .black
    }

    // MARK: - 覆盖层

    private var settingsButton: some View {
        Button {
            showPanel = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.32))
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var pauseBadge: some View {
        Group {
            if !playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 54, weight: .thin))
                    .foregroundColor(.white.opacity(0.18))
                    .allowsHitTesting(false)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(playing ? "朗读中" : "已暂停")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.35))
            if follow {
                Text(follower.statusText)
                    .font(.system(size: 12))
                    .foregroundColor(follower.running ? Color.green.opacity(0.75) : Color.orange.opacity(0.75))
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .allowsHitTesting(false)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("提词设置").font(.system(size: 18, weight: .semibold))
                Spacer()
                Button("完成") { showPanel = false }
            }

            sliderRow(title: "字号", value: $fontSize, range: 24...110, step: 2)
            sliderRow(title: "行距", value: $lineSpacing, range: 0...40, step: 2)
            sliderRow(title: "速度", value: $speed, range: 5...120, step: 1)

            Toggle("左右镜像（提词器玻璃用）", isOn: $mirrored)
            Toggle("AI语速（台词跟着你念的速度滚）", isOn: $follow)

            VStack(alignment: .leading, spacing: 8) {
                Text("悬浮窗底色")
                    .font(.system(size: 14))
                HStack(spacing: 10) {
                    ForEach(PipBackdrop.allCases) { item in
                        Button {
                            backdropRaw = item.rawValue
                        } label: {
                            VStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color(uiColor: item.uiColor))
                                    .frame(height: 34)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(Color.white.opacity(backdropRaw == item.rawValue ? 0.95 : 0.18),
                                                    lineWidth: backdropRaw == item.rawValue ? 2 : 1)
                                    )
                                    .overlay(
                                        Group {
                                            if item == .transparent {
                                                Text("透明")
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.white.opacity(0.85))
                                            }
                                        }
                                    )
                                Text(item.title)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if currentBackdrop == .transparent {
                    Text("画中画窗口本身是系统图层，纯透明在多数机型显示为黑底；要真抠像建议用绿幕。")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
            }

            Button {
                if pip.active || pip.starting {
                    pip.stop()
                    follower.sharesAudioSession = false
                } else {
                    pip.backdrop = currentBackdrop
                    pip.voiceMode = follow && follower.running
                    follower.sharesAudioSession = pip.voiceMode
                    let attr = prompterAttributed()
                    let sp = CGFloat(speed)
                    // 面板必须先收起来，画中画要在正常前台界面里才起得来
                    showPanel = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        pip.start(attributed: attr, speed: sp)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: pip.active ? "pip.exit" : "pip.enter")
                    Text(pip.starting ? "正在打开悬浮窗…" : (pip.active ? "关闭悬浮窗" : "开悬浮窗（边用微信边看）"))
                    Spacer()
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .foregroundColor(.white)

            if !pip.message.isEmpty {
                Text(pip.message)
                    .font(.caption)
                    .foregroundColor(.orange)
            }

            if follow {
                Text(follower.statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                if !follower.heardText.isEmpty {
                    Text("听到：\(follower.heardText)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 12) {
                Button {
                    offset = 0
                } label: {
                    Text("回到开头")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)

                Button {
                    dismiss()
                } label: {
                    Text("退出提词")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.28)))
                }
                .buttonStyle(.plain)
            }
            .foregroundColor(.white)

            Spacer(minLength: 0)
        }
        .padding(20)
        .preferredColorScheme(.dark)
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14))
                .frame(width: 40, alignment: .leading)
            Slider(value: value, in: range, step: step)
            Text("\(Int(value.wrappedValue))")
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    // MARK: - 逻辑

    private func togglePlay() {
        playing.toggle()
        lastTick = Date()
    }

    private func clamp(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), maxOffset)
    }

    private func tick(_ now: Date) {
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        guard dt > 0, dt < 0.5 else { return }

        if follow && follower.running {
            // 和开拍 AI 语速一致：念到的那一行平滑走到屏幕偏上，停口就停
            pip.voiceMode = true
            pip.setProgress(CGFloat(follower.progress))
            let aim = CGFloat(follower.progress) * contentHeight - viewHeight * 0.30
            let target = clamp(aim)
            let diff = target - offset
            if abs(diff) > 0.6 {
                offset = clamp(offset + diff * min(1, CGFloat(dt) * 4))
            }
            return
        }

        pip.voiceMode = false
        guard playing else { return }
        offset = clamp(offset + CGFloat(speed) * CGFloat(dt))
        if offset >= maxOffset - 0.5 {
            playing = false
        }
    }
}
