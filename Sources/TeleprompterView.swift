import SwiftUI
import UIKit

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    // iOS 16 才有 persistentSystemOverlays，15 上原样返回
    @ViewBuilder func hideSystemOverlays() -> some View {
        if #available(iOS 16.0, *) {
            self.persistentSystemOverlays(.hidden)
        } else {
            self
        }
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

    @StateObject private var follower = SpeechFollower()

    @State private var offset: CGFloat = 0
    @State private var playing: Bool = false
    @State private var showPanel: Bool = false
    @State private var contentHeight: CGFloat = 0
    @State private var viewHeight: CGFloat = 0
    @State private var dragBase: CGFloat? = nil
    @State private var lastTick: Date = Date()
    @State private var timer = Timer.publish(every: 0.03, on: .main, in: .common).autoconnect()

    private var maxOffset: CGFloat {
        max(0, contentHeight - viewHeight * 0.25)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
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
            .onAppear { viewHeight = geo.size.height }
            .onChange(of: geo.size) { newSize in viewHeight = newSize.height }
        }
        .preferredColorScheme(.dark)
        .hideSystemOverlays()
        .onPreferenceChange(HeightKey.self) { value in
            if value > 0 { contentHeight = value }
        }
        .onReceive(timer) { now in tick(now) }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            follower.load(script.text)
            if follow { follower.start(script.text) }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            follower.stop()
        }
        .onChange(of: follow) { isOn in
            if isOn {
                follower.start(script.text)
            } else {
                follower.stop()
            }
        }
        .sheet(isPresented: $showPanel) {
            if #available(iOS 16.0, *) {
                panel
                    .presentationDetents([.height(400), .large])
                    .presentationDragIndicator(.visible)
            } else {
                panel
            }
        }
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
            Toggle("语音跟读（念到哪滚到哪）", isOn: $follow)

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
            let target = CGFloat(follower.progress) * maxOffset
            let diff = target - offset
            if abs(diff) > 0.6 {
                offset = clamp(offset + diff * min(1, CGFloat(dt) * 4))
            }
            return
        }

        guard playing else { return }
        offset = clamp(offset + CGFloat(speed) * CGFloat(dt))
        if offset >= maxOffset - 0.5 {
            playing = false
        }
    }
}
