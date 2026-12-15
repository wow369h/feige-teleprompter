import SwiftUI
import UIKit
import QuartzCore

/// 提词主界面。设置项跟悬浮窗共用一份，改了立刻同步到画中画里。
struct TeleprompterView: View {
    let script: Script
    var onOpenLibrary: (() -> Void)? = nil
    var onExit: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var settings = PrompterSettings.shared
    @ObservedObject private var pip = PiPPrompter.shared
    @StateObject private var follower = SpeechFollower()

    @State private var playing: Bool = false
    @State private var showPanel = false
    @State private var resetToken: Int = 0
    @State private var attributed = NSAttributedString()
    /// 切好段的正文：表格只渲染可见的几屏，长稿才不会卡
    @State private var paragraphs: [NSAttributedString] = []
    /// 只用来把跟读进度同步给画中画（滚动本身在 UITextView 里跑）
    @State private var progressTimer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    /// 设置任何一个字段变了就重排
    private var signature: String {
        [
            "\(settings.fontSize)", "\(settings.lineSpace)", "\(settings.margin)",
            settings.textColorHex, "\(settings.overrideColor)", settings.styleRaw,
            "\(settings.bgOpacity)", "\(settings.rotation)", "\(settings.mirror)",
            "\(settings.loop)"
        ].joined(separator: "|")
    }

    var body: some View {
        GeometryReader { geo in
            let rotated = settings.rotation % 180 == 90
            let boxW = rotated ? geo.size.height : geo.size.width
            let boxH = rotated ? geo.size.width : geo.size.height

            ZStack {
                background.ignoresSafeArea()

                contentBox(width: boxW, height: boxH)
                    .frame(width: boxW, height: boxH)
                    .rotationEffect(.degrees(Double(settings.rotation)))
                    .scaleEffect(x: settings.mirror ? -1 : 1, y: 1)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .overlay(alignment: .topTrailing) { settingsButton }
            .overlay(alignment: .bottom) { footer }
            .overlay(alignment: .top) { statusBar }
        }
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(.hidden)
        .onReceive(progressTimer) { _ in
            if settings.mode == .ai {
                pip.setProgress(CGFloat(follower.progress))
            }
        }
        .onAppear {
            RunLog.mark("进入提词：《\(script.title)》\(script.text.count) 字 rich=\(script.isRich)")
            UIApplication.shared.isIdleTimerDisabled = true
            rebuild()
            RunLog.mark("正文构建完成，排版中")
            follower.load(script.text)
            if settings.mode == .ai { startFollow() }
        }
        .onDisappear {
            RunLog.mark("离开提词（悬浮窗 active=\(pip.active) starting=\(pip.starting)）")
            UIApplication.shared.isIdleTimerDisabled = false
            // 悬浮窗正在起 / 已经起来时，识别和音频都不能停：
            // 停了麦克风，AI 跟读就断，音频会话一关还会把保活静音播也一起掐掉
            if !pip.active && !pip.starting {
                follower.stop()
                pip.stop()
            }
        }
        .onChange(of: signature) { _ in
            rebuild()
            pip.refresh(script: script)
        }
        .onChange(of: settings.modeRaw) { _ in
            if settings.mode == .ai {
                startFollow()
            } else {
                follower.stop()
            }
        }
        .onChange(of: settings.languageRaw) { _ in
            if settings.mode == .ai && follower.running { startFollow() }
        }
        .sheet(isPresented: $showPanel) {
            SettingsPanel(script: script,
                          onOpenLibrary: onOpenLibrary,
                          onExit: onExit ?? { dismiss() })
                .environmentObject(settings)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 视图

    private var background: Color {
        let base = Color(uiColor: settings.style.color)
        let alpha = min(1, max(0, settings.bgOpacity / 100))
        return base.opacity(alpha)
    }

    private func contentBox(width: CGFloat, height: CGFloat) -> some View {
        PrompterScroll(paragraphs: paragraphs,
                       signature: signature,
                       speed: Double(settings.speed),
                       playing: playing,
                       isAI: settings.mode == .ai,
                       progress: Double(follower.progress),
                       loop: settings.loop,
                       topInset: height * 0.34,
                       inset: CGFloat(settings.margin),
                       resetToken: resetToken,
                       onSingleTap: { togglePlay() },
                       onDoubleTap: { resetToken += 1 },
                       onUserSeek: { p in follower.seek(to: p) })
            .frame(width: width, height: height)
            .clipped()
    }

    private var settingsButton: some View {
        Button {
            showPanel = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(settings.style.prefersLightText ? .white.opacity(0.35) : .black.opacity(0.35))
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(playing ? "朗读中" : "已暂停")
                .font(.system(size: 12))
                .foregroundColor(settings.style.prefersLightText ? .white.opacity(0.4) : .black.opacity(0.4))
            if settings.mode == .ai {
                Text(follower.statusText)
                    .font(.system(size: 12))
                    .foregroundColor(follower.running ? Color.green.opacity(0.85) : Color.orange.opacity(0.85))
            }
            if pip.active {
                Text("悬浮中")
                    .font(.system(size: 12))
                    .foregroundColor(Color.blue.opacity(0.85))
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .allowsHitTesting(false)
    }

    private var statusBar: some View {
        Group {
            if !pip.statusText.isEmpty {
                Text(pip.statusText)
                    .font(.system(size: 13))
                    .foregroundColor(.orange)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 逻辑

    private func rebuild() {
        let t0 = CACurrentMediaTime()
        attributed = PrompterText.attributed(script: script,
                                             settings: settings,
                                             fontSize: CGFloat(settings.fontSize))
        paragraphs = PrompterScroll.splitParagraphs(attributed)
        RunLog.log("rebuild 富文本 \(attributed.length) 字 / \(paragraphs.count) 段，耗时 \(Int((CACurrentMediaTime() - t0) * 1000))ms")
    }

    private func startFollow() {
        follower.language = settings.language
        follower.sharesAudioSession = pip.active
        follower.start(script.text)
    }

    private func togglePlay() {
        playing.toggle()
    }
}

// MARK: - 设置面板（照开拍「悬浮窗设置」那一页做）

struct SettingsPanel: View {
    let script: Script
    var onOpenLibrary: (() -> Void)?
    var onExit: () -> Void

    @EnvironmentObject private var settings: PrompterSettings
    @ObservedObject private var pip = PiPPrompter.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                preview
                targetRow
                modeRow
                languageRow
                loopRow
                sliderRow(title: "文字大小", value: $settings.fontSize, range: 24...110, step: 2)
                sliderRow(title: "滚动速度",
                          value: $settings.speed,
                          range: 5...120,
                          step: 1,
                          disabled: settings.mode == .ai,
                          note: settings.mode == .ai ? "AI语速模式下由你的语速决定" : nil)
                colorRow
                backdropRow
                sliderRow(title: "背景透明", value: $settings.bgOpacity, range: 0...100, step: 5,
                          note: settings.bgOpacity <= 5 ? "已设为透明。画中画是系统图层，不做透明合成，实际会显示黑底；要抠像请用绿幕" : nil)
                rotateRow
                if !pip.statusText.isEmpty {
                    Text(pip.statusText)
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
                floatingButton
                footerButtons
            }
            .padding(20)
        }
        .background(Color(red: 0.09, green: 0.09, blue: 0.10).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack {
            Text("悬浮窗设置").font(.system(size: 18, weight: .semibold))
            Spacer()
            Button("完成") { dismiss() }
        }
    }

    /// 脚本预览：和开拍一样，顶上先看一眼稿子
    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(script.title.isEmpty ? "未命名" : script.title)
                .font(.system(size: 17, weight: .bold))
            Text(script.lines.prefix(4).joined(separator: "\n"))
                .font(.system(size: 15))
                .lineLimit(4)
        }
        .foregroundColor(.white)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black))
    }

    private var targetRow: some View {
        HStack(alignment: .center, spacing: 10) {
            label("悬浮软件")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(FloatingTarget.all, id: \.self) { name in
                        Button {
                            settings.targetApp = name
                        } label: {
                            Text(name)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .frame(width: 46, height: 46)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.white.opacity(0.10))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(settings.targetApp == name ? Color.blue : Color.clear, lineWidth: 2)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var modeRow: some View {
        HStack(spacing: 10) {
            label("提词模式")
            HStack(spacing: 0) {
                ForEach(ScrollMode.allCases) { mode in
                    Button {
                        settings.modeRaw = mode.rawValue
                    } label: {
                        Text(mode.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(settings.mode == mode ? .white : .white.opacity(0.55))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(settings.mode == mode ? Color.blue : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
        }
    }

    private var languageRow: some View {
        HStack(spacing: 16) {
            label("识别语言")
            ForEach(SpeechLanguage.allCases) { lang in
                Button {
                    settings.languageRaw = lang.rawValue
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(settings.language == lang ? Color.blue : Color.white.opacity(0.18))
                            .frame(width: 22, height: 22)
                            .overlay(
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .opacity(settings.language == lang ? 1 : 0)
                            )
                        Text(lang.title)
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    private var loopRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $settings.loop) {
                Text("循环滚动").font(.system(size: 15))
            }
            .tint(.green)
            Text("开启后，脚本将循环滚动播放，直播提词更轻松。")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
        }
    }

    private var colorRow: some View {
        HStack(spacing: 10) {
            label("文字颜色")
            HStack(spacing: 9) {
                ForEach(PrompterPalette.colors) { item in
                    Button {
                        settings.textColorHex = item.id
                    } label: {
                        Circle()
                            .fill(Color(uiColor: item.uiColor))
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: settings.textColorHex == item.id ? 2.5 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var backdropRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                label("底色")
                ForEach(BackdropStyle.allCases) { style in
                    Button {
                        settings.styleRaw = style.rawValue
                    } label: {
                        Text(style.title)
                            .font(.system(size: 13))
                            .foregroundColor(style == .white ? .black : .white)
                            .frame(width: 52, height: 32)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: style.color)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(settings.styleRaw == style.rawValue ? Color.blue : Color.white.opacity(0.15),
                                            lineWidth: settings.styleRaw == style.rawValue ? 2 : 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            if script.isRich {
                Toggle(isOn: $settings.overrideColor) {
                    Text("统一字色（关掉就按 Word 文档原色）")
                        .font(.system(size: 13))
                }
                .tint(.blue)
            }
        }
    }

    private var rotateRow: some View {
        HStack(spacing: 10) {
            label("旋转 90°")
            Button {
                settings.rotation = (settings.rotation + 270) % 360
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 52, height: 40)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Button {
                settings.rotation = (settings.rotation + 90) % 360
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 52, height: 40)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Text("当前 \(settings.rotation)°")
                .font(.caption)
                .foregroundColor(.white.opacity(0.4))
            Spacer()
        }
    }

    private var floatingButton: some View {
        Button {
            if pip.active || pip.starting {
                pip.stop()
            } else {
                // 先起悬浮窗再退界面：反过来的话 onDisappear 里的 pip.stop() 会把刚起来的窗口掐掉，
                // 这也是之前「点开启悬浮窗没反应」的直接原因之一。
                let s = script
                pip.start(script: s)
                dismiss()
            }
        } label: {
            Text(pip.starting ? "正在打开悬浮窗…" : (pip.active ? "关闭悬浮窗" : "开启悬浮窗"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.blue))
        }
        .buttonStyle(.plain)
    }

    private var footerButtons: some View {
        HStack(spacing: 12) {
            if let open = onOpenLibrary {
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { open() }
                } label: {
                    Text("稿件库 / 导入 Word")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onExit() }
            } label: {
                Text("退出提词")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.28)))
            }
            .buttonStyle(.plain)
        }
        .foregroundColor(.white)
    }

    // MARK: - 小组件

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundColor(.white.opacity(0.9))
            .frame(width: 72, alignment: .leading)
    }

    private func sliderRow(title: String,
                           value: Binding<Double>,
                           range: ClosedRange<Double>,
                           step: Double,
                           disabled: Bool = false,
                           note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.system(size: 14))
                    .foregroundColor(.white.opacity(disabled ? 0.35 : 0.9))
                    .frame(width: 72, alignment: .leading)
                Slider(value: value, in: range, step: step)
                    .tint(disabled ? .gray : .white)
                    .disabled(disabled)
                Text("\(Int(value.wrappedValue))")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(disabled ? 0.3 : 0.5))
                    .frame(width: 34, alignment: .trailing)
            }
            if let note = note {
                Text(note)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.leading, 82)
            }
        }
    }
}
