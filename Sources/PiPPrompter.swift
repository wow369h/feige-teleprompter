import Foundation
import AVKit
import AVFoundation
import QuartzCore
import UIKit

/// 悬浮提词窗：走系统「画中画」，能浮在微信、抖音、相机上面。
/// 内容用离屏视图逐帧画成视频帧推给画中画层，所以 Word 的颜色、加粗、底色都能带过来。
/// 设置项和主界面共用一份 PrompterSettings（字号 / 行距 / 边距 / 颜色 / 镜像 / 旋转 / 底色 / 透明度 / 循环 / 提词模式）。
final class PiPPrompter: NSObject, ObservableObject {

    static let shared = PiPPrompter()

    @Published var active = false        // 悬浮窗真的浮起来了
    @Published var starting = false      // 正在等系统给窗口
    @Published var playing = true
    @Published var statusText = ""       // 给用户看的进度 / 失败原因

    let settings = PrompterSettings.shared
    let displayLayer = AVSampleBufferDisplayLayer()

    private var controller: AVPictureInPictureController?
    private var possibleObs: NSKeyValueObservation?
    private var deadline: DispatchWorkItem?
    private var retryTimer: Timer?
    private var timebase: CMTimebase?
    private var retried = 0

    private var container: UIView?
    private var textView: UILabel?
    private var hostView: UIView?
    private var firstFramePushed = false
    private var timer: Timer?
    private var keepAlive: AVAudioPlayer?

    private var script: Script?
    private var offset: CGFloat = 0
    private var contentHeight: CGFloat = 0
    private var voiceProgress: CGFloat = 0
    private var lastTick = Date()

    private let renderSize = CGSize(width: 640, height: 360)

    override init() {
        super.init()
        displayLayer.videoGravity = .resize
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(appDidBackground),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: nil)
    }

    var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    private var swapped: Bool {
        let r = ((settings.rotation % 360) + 360) % 360
        return r == 90 || r == 270
    }

    // MARK: - 开 / 关

    func start(script: Script) {
        self.script = script

        RunLog.mark("悬浮窗 start：字数 \(script.text.count)")
        guard isSupported else {
            statusText = "这台手机不支持画中画，悬浮窗用不了"
            RunLog.log("PiP 不支持（isPictureInPictureSupported=false）")
            return
        }

        configureAudio()
        startKeepAlive()

        offset = 0
        voiceProgress = 0
        playing = true
        firstFramePushed = false
        retried = 0
        statusText = "正在申请悬浮窗…"

        // 先把宿主视图挂到窗口，排版视图才能跟着进层级（否则截帧全黑）
        attachHost()
        layout()
        setupTimebase()
        // 先把画面推进层里：显示层有内容，系统才会认为这个画中画可用
        drawFrame()
        drawFrame()
        buildController()
        drawFrame()

        startTimer()
        beginStartFlow()
    }

    func stop() {
        possibleObs?.invalidate()
        possibleObs = nil
        deadline?.cancel()
        deadline = nil
        retryTimer?.invalidate()
        retryTimer = nil
        controller?.stopPictureInPicture()
        controller = nil
        stopTimer()
        stopKeepAlive()
        active = false
        starting = false
        playing = false
        statusText = ""
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func togglePlay() {
        playing.toggle()
        lastTick = Date()
    }

    /// 设置或稿件改了以后重排（滚动位置按比例留在原地）
    func refresh(script: Script?) {
        if let s = script { self.script = s }
        guard container != nil, contentHeight > 0 else { return }
        let ratio = offset / contentHeight
        layout()
        offset = min(max(0, ratio * contentHeight), maxOffset)
        drawFrame()
    }

    /// AI语速的进度（0…1），主界面每帧喂进来
    func setProgress(_ p: CGFloat) {
        voiceProgress = min(max(p, 0), 1)
    }

    // MARK: - 声音通道（悬浮窗能在后台活着的关键）

    private func configureAudio() {
        let session = AVAudioSession.sharedInstance()
        do {
            if settings.mode == .ai {
                // 又要听麦克风又要保活，和直播的音频混着来，别把人家直播掐了
                try session.setCategory(.playAndRecord,
                                        mode: .measurement,
                                        options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            } else {
                try session.setCategory(.playback,
                                        mode: .moviePlayback,
                                        options: [.mixWithOthers])
            }
            try session.setActive(true)
            RunLog.log("音频通道就绪 category=\(session.category.rawValue) mode=\(session.mode.rawValue)")
        } catch {
            statusText = "音频通道打不开：\(error.localizedDescription)"
            RunLog.log("音频通道失败：\(error.localizedDescription)")
        }
    }

    /// 循环播一段静音：不这么做，切到别的 App 后系统会把本 App 冻住，画中画随即消失
    private func startKeepAlive() {
        guard keepAlive == nil else {
            keepAlive?.play()
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("feige_tp_silent.wav")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? makeSilentWav().write(to: url)
        }
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.numberOfLoops = -1
        player.volume = 1.0
        player.prepareToPlay()
        player.play()
        keepAlive = player
    }

    private func stopKeepAlive() {
        keepAlive?.stop()
        keepAlive = nil
    }

    private func makeSilentWav() -> Data {
        let sampleRate = 44100
        let frames = sampleRate      // 1 秒
        let dataSize = frames * 2
        var d = Data()

        func put32(_ v: UInt32) {
            var x = v.littleEndian
            d.append(withUnsafeBytes(of: &x) { Data($0) })
        }
        func put16(_ v: UInt16) {
            var x = v.littleEndian
            d.append(withUnsafeBytes(of: &x) { Data($0) })
        }

        d.append(contentsOf: Array("RIFF".utf8))
        put32(UInt32(36 + dataSize))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        put32(16)
        put16(1)                       // PCM
        put16(1)                       // 单声道
        put32(UInt32(sampleRate))
        put32(UInt32(sampleRate * 2))
        put16(2)
        put16(16)
        d.append(contentsOf: Array("data".utf8))
        put32(UInt32(dataSize))
        d.append(Data(repeating: 0, count: dataSize))
        return d
    }

    // MARK: - 画中画就位

    @objc private func appDidBackground() {
        guard let c = controller, !c.isPictureInPictureActive else { return }
        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
        }
    }

    private func setupTimebase() {
        guard displayLayer.controlTimebase == nil else { return }
        var tb: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                        sourceClock: CMClockGetHostTimeClock(),
                                        timebaseOut: &tb)
        if let tb = tb {
            CMTimebaseSetTime(tb, time: .zero)
            CMTimebaseSetRate(tb, rate: 1)
            displayLayer.controlTimebase = tb
            timebase = tb
        }
    }

    /// 显示层必须挂在一个真实窗口上，挂在 SwiftUI 视图里面板一收就被拆走
    private func attachHost() {
        if let v = hostView, v.window != nil {
            v.alpha = 0.05
            return
        }
        guard let win = Self.currentWindow() else {
            statusText = "找不到可用窗口"
            RunLog.log("PiP 找不到窗口：connectedScenes=\(UIApplication.shared.connectedScenes.count)")
            return
        }
        let size = renderSize
        let y = max(0, win.bounds.height - size.height)
        let v = UIView(frame: CGRect(x: 0, y: y, width: size.width, height: size.height))
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.clipsToBounds = true
        // 不能设成 0：alpha 为 0 系统会当成不可见，画中画永远不就绪；0.05 肉眼几乎看不见
        v.alpha = 0.05
        displayLayer.frame = CGRect(origin: .zero, size: size)
        if displayLayer.superlayer == nil {
            v.layer.addSublayer(displayLayer)
        }
        win.addSubview(v)
        hostView = v
        RunLog.log("PiP 宿主视图已挂上 window=\(Int(win.bounds.width))x\(Int(win.bounds.height)) key=\(win.isKeyWindow)")
    }

    private static func currentWindow() -> UIWindow? {
        var fallback: UIWindow?
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for w in scene.windows where !w.isHidden && w.alpha > 0 {
                if w.isKeyWindow { return w }
                if fallback == nil { fallback = w }
            }
        }
        if let f = fallback { return f }
        return UIApplication.shared.windows.first { !$0.isHidden }
    }

    private func buildController() {
        possibleObs?.invalidate()
        possibleObs = nil
        controller?.delegate = nil
        controller = nil

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        // 照开拍那种悬浮窗来：不要播放/暂停、快退快进那一排控件，只留一个纯净的提词卡片
        c.requiresLinearPlayback = true
        controller = c
    }

    /// isReadyForDisplay 要 iOS 17.4+，低版本只记状态码
    private var layerReadyText: String {
        if #available(iOS 17.4, *) {
            return "\(displayLayer.isReadyForDisplay)"
        }
        return "n/a"
    }

    private func beginStartFlow() {
        starting = true
        deadline?.cancel()
        deadline = nil
        retryTimer?.invalidate()
        retryTimer = nil
        retried = 0

        guard let c = controller else {
            starting = false
            statusText = "画中画控制器创建失败"
            RunLog.log("PiP 控制器创建失败")
            return
        }

        RunLog.log("PiP 申请开始 possible=\(c.isPictureInPicturePossible) layerReady=\(layerReadyText) layerStatus=\(displayLayer.status.rawValue) appState=\(UIApplication.shared.applicationState.rawValue)")

        observePossible(c)
        if c.isPictureInPicturePossible { requestStart() }

        // iOS 里 possible 常常要两三秒才变 true，所以每隔 1.2 秒重建一次控制器（重建会让系统重新评估），
        // 最多十次。以前这里是 4 秒一次性判定，报完错就彻底放弃，等于一次没成就不给机会。
        let t = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.retryTick()
        }
        RunLoop.main.add(t, forMode: .common)
        retryTimer = t
    }

    private func observePossible(_ c: AVPictureInPictureController) {
        possibleObs?.invalidate()
        possibleObs = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
            guard let self = self else { return }
            RunLog.log("PiP possible 变为 \(ctrl.isPictureInPicturePossible)")
            guard ctrl.isPictureInPicturePossible else { return }
            self.requestStart()
        }
    }

    private func requestStart() {
        guard let c = controller, starting, !active else { return }
        guard c.isPictureInPicturePossible else { return }
        RunLog.log("PiP 调用 startPictureInPicture")
        c.startPictureInPicture()
    }

    private func retryTick() {
        guard starting, !active else {
            retryTimer?.invalidate()
            retryTimer = nil
            return
        }
        retried += 1
        guard retried <= 10 else {
            retryTimer?.invalidate()
            retryTimer = nil
            starting = false
            let possible = controller?.isPictureInPicturePossible ?? false
            statusText = possible
                ? "画中画被系统拦住了：设置 → 通用 → 画中画，打开「自动开启画中画」"
                : "悬浮窗没起来：系统没给画中画窗口。把 App 留在前台再点一次；还不行就导出日志发我"
            RunLog.log("PiP 放弃 possible=\(possible) layerReady=\(layerReadyText) layerStatus=\(displayLayer.status.rawValue) retried=\(retried)")
            return
        }

        statusText = "正在申请悬浮窗…第 \(retried) 次"
        attachHost()
        drawFrame()
        buildController()
        drawFrame()
        if let c = controller {
            observePossible(c)
            RunLog.log("PiP 第 \(retried) 次重建 controller possible=\(c.isPictureInPicturePossible) layerReady=\(layerReadyText)")
            if c.isPictureInPicturePossible { requestStart() }
        }
    }

    // MARK: - 排版

    private var backdropColor: UIColor? {
        if settings.bgOpacity <= 0.5 { return nil }
        let alpha = CGFloat(min(100, max(0, settings.bgOpacity)) / 100)
        return settings.style.color.withAlphaComponent(alpha)
    }

    private func layout() {
        guard let script = script else { return }
        let t0 = CACurrentMediaTime()

        let layoutW = swapped ? renderSize.height : renderSize.width
        let layoutH = swapped ? renderSize.width : renderSize.height
        let inset = CGFloat(settings.margin)

        let box = UIView(frame: CGRect(x: 0, y: 0, width: layoutW, height: layoutH))
        box.backgroundColor = backdropColor ?? .clear
        box.clipsToBounds = true

        let textW = max(40, layoutW - inset * 2)
        // 用 UILabel 而不是 UITextView：UITextView 的文字是 TextKit 的独立图层，
        // layer.render(in:) 抓不到，抓出来就是一整块黑（悬浮窗全黑的根因）；
        // UILabel 的文字走普通图层绘制，能正常截进视频帧里。
        let label = UILabel(frame: CGRect(x: inset, y: 0, width: textW, height: layoutH))
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.backgroundColor = .clear
        label.attributedText = PrompterText.attributed(script: script,
                                                      settings: settings,
                                                      fontSize: pipFontSize())

        let fitted = label.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude))
        // 开拍那样：第一行落在卡片偏上的位置，下面留白，滚起来才有提词的感觉
        label.frame = CGRect(x: inset, y: pipTopPad, width: textW, height: max(fitted.height, layoutH))

        box.addSubview(label)
        box.layoutIfNeeded()

        container = box
        textView = label
        contentHeight = max(fitted.height + pipTopPad + layoutH * 0.5, layoutH)
        // 排版视图必须真的挂进窗口层级，否则 layer 里没有内容，截帧还是黑的
        if let host = hostView {
            box.removeFromSuperview()
            host.addSubview(box)
        }
        RunLog.log("PiP 排版 \(script.text.count) 字，内容高 \(Int(contentHeight))，耗时 \(Int((CACurrentMediaTime() - t0) * 1000))ms")
    }

    /// 悬浮窗比全屏小，字号按同一滑块缩一档
    private func pipFontSize() -> CGFloat {
        max(10, CGFloat(settings.fontSize) * 0.62)
    }

    /// 卡片里第一行文字的上边距（跟全屏提词一个比例）
    private var pipTopPad: CGFloat {
        layoutHeight * 0.34
    }

    private var layoutHeight: CGFloat {
        swapped ? renderSize.width : renderSize.height
    }

    private var maxOffset: CGFloat {
        max(0, contentHeight - layoutHeight * 0.22)
    }

    // MARK: - 计时

    private func startTimer() {
        stopTimer()
        lastTick = Date()
        let t = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard container != nil else { return }
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        guard dt > 0, dt < 0.5 else { return }

        if settings.mode == .ai {
            // 开拍那套：念到的那一行平滑走到偏上位置，停口就停
            let aim = voiceProgress * contentHeight - layoutHeight * 0.30
            let target = min(max(0, aim), maxOffset)
            let diff = target - offset
            if abs(diff) > 0.6 {
                offset = min(maxOffset, max(0, offset + diff * min(1, CGFloat(dt) * 4)))
            }
        } else if playing {
            let step = CGFloat(settings.speed) * 0.55 * CGFloat(dt)
            offset += step
            if offset >= maxOffset {
                if settings.loop {
                    offset = 0          // 循环滚动：从头再来
                } else {
                    offset = maxOffset
                    playing = false
                }
            }
        }
        drawFrame()
    }

    // MARK: - 出帧

    private func drawFrame() {
        guard let box = container, let tv = textView else { return }
        tv.frame.origin.y = pipTopPad - offset

        guard let buffer = makePixelBuffer() else { return }
        fill(buffer, with: box)

        // 头一帧自检：数一下画面里有没有亮像素，日志里一看就知道是「渲染没内容」还是「系统没显示」
        if !firstFramePushed {
            RunLog.log("首帧渲染：亮像素采样 \(nonEmptyPixels(buffer))，字号 \(Int(pipFontSize()))，内容高 \(Int(contentHeight))，box=\(Int(box.bounds.width))x\(Int(box.bounds.height))，文本 \(textView?.attributedText?.length ?? -1) 字")
        }

        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        guard displayLayer.status != .failed else { return }
        guard let sample = makeSampleBuffer(buffer) else { return }

        // 第一帧必须硬推：刚建好的显示层 isReadyForMoreMediaData 是 false，
        // 拿它当闸门会导致一帧都进不去、画中画永远不就绪。
        if firstFramePushed && !displayLayer.isReadyForMoreMediaData { return }
        displayLayer.enqueue(sample)
        firstFramePushed = true
    }

    private func nonEmptyPixels(_ buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return -1 }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var count = 0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let o = y * bpr + x * 4
                if Int(p[o]) + Int(p[o + 1]) + Int(p[o + 2]) > 60 { count += 1 }
                x += 8
            }
            y += 8
        }
        return count
    }

    private func fill(_ buffer: CVPixelBuffer, with box: UIView) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(data: base,
                                  width: Int(renderSize.width),
                                  height: Int(renderSize.height),
                                  bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }

        let full = CGRect(origin: .zero, size: renderSize)
        ctx.clear(full)
        if let bg = backdropColor {
            ctx.setFillColor(bg.cgColor)
            ctx.fill(full)
        }

        let layoutW = swapped ? renderSize.height : renderSize.width
        let layoutH = swapped ? renderSize.width : renderSize.height

        ctx.saveGState()
        ctx.translateBy(x: renderSize.width / 2, y: renderSize.height / 2)
        let deg = ((settings.rotation % 360) + 360) % 360
        if deg != 0 {
            ctx.rotate(by: CGFloat(deg) * .pi / 180)
        }
        if settings.mirror {
            ctx.scaleBy(x: -1, y: 1)
        }
        ctx.translateBy(x: -layoutW / 2, y: -layoutH / 2)
        ctx.translateBy(x: 0, y: layoutH)
        ctx.scaleBy(x: 1, y: -1)

        UIGraphicsPushContext(ctx)
        box.layer.render(in: ctx)
        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    private func makePixelBuffer() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault,
                                         Int(renderSize.width),
                                         Int(renderSize.height),
                                         kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary,
                                         &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    private func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                     imageBuffer: pixelBuffer,
                                                     formatDescriptionOut: &format)
        guard let desc = format else { return nil }

        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)

        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pixelBuffer,
                                                 formatDescription: desc,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let buffer = sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true) {
            let list = attachments as NSArray
            if let first = list.firstObject as? NSMutableDictionary {
                first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
            }
        }
        return buffer
    }
}

// MARK: - 画中画回调

extension PiPPrompter: AVPictureInPictureControllerDelegate {

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        RunLog.mark("悬浮窗已浮起来 ✓")
        active = true
        starting = false
        statusText = ""
        deadline?.cancel()
        deadline = nil
        retryTimer?.invalidate()
        retryTimer = nil
        possibleObs?.invalidate()
        possibleObs = nil
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        RunLog.log("PiP willStart 回调")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        RunLog.log("PiP didStop 回调")
        active = false
        starting = false
        stopTimer()
        stopKeepAlive()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        RunLog.log("PiP 启动失败：\(error.localizedDescription) code=\((error as NSError).code) domain=\((error as NSError).domain)")
        active = false
        starting = false
        statusText = "悬浮窗没起来：\(error.localizedDescription)"
        stopTimer()
    }
}

extension PiPPrompter: AVPictureInPictureSampleBufferPlaybackDelegate {

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        self.playing = playing
        lastTick = Date()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        // 用一段很长的有限时长，而不是「无限」：无限会被系统当成直播，
        // 悬浮窗左下角挂一个「直播」角标，还带时间轴，开拍那边是没有这些的
        CMTimeRange(start: .zero, duration: CMTime(seconds: 12 * 3600, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        let delta = CGFloat(skipInterval.seconds) * CGFloat(settings.speed) * 3
        offset = min(max(0, offset + delta), maxOffset)
        lastTick = Date()
        drawFrame()
        completionHandler()
    }
}
