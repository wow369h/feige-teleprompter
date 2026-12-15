import Foundation
import AVKit
import AVFoundation
import UIKit

/// 悬浮窗底色。黑底自动反白字；白底和绿幕保留 Word 原色；透明受系统限制（画中画图层本身不透明，多数机型会显示成黑底，配绿幕后期抠更稳）。
enum PipBackdrop: Int, CaseIterable, Identifiable {
    case black = 0
    case white = 1
    case green = 2
    case transparent = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .black: return "黑"
        case .white: return "白"
        case .green: return "绿幕"
        case .transparent: return "透明"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .black: return .black
        case .white: return .white
        case .green: return UIColor(red: 0.0, green: 0.70, blue: 0.24, alpha: 1)
        case .transparent: return .clear
        }
    }

    /// 深色底要把黑字反白
    var needsLightText: Bool {
        self == .black || self == .transparent
    }
}

/// 悬浮提词窗：系统「画中画」，可以浮在微信、相机、抖音上面。
/// 内容用离屏视图渲染成视频帧推给画中画层，Word 的颜色、加粗、底色在悬浮窗里一样保留。
/// 滚动方式和主界面一致：匀速平滑滚动；开「AI语速」时念到哪滚到哪。
final class PiPPrompter: NSObject, ObservableObject {

    static let shared = PiPPrompter()

    @Published var active = false        // 画中画窗口已经真的浮起来了
    @Published var starting = false      // 正在等画中画就绪
    @Published var playing = true
    @Published var message = ""
    @Published var voiceMode = false
    @Published var backdrop: PipBackdrop = .black {
        didSet { applyBackdrop() }
    }

    /// 画中画显示层：界面里必须有一个真实尺寸的宿主视图把它挂上去，否则画中画就绪不了
    let displayLayer = AVSampleBufferDisplayLayer()

    private var controller: AVPictureInPictureController?
    private var possibleObs: NSKeyValueObservation?
    private var startDeadline: DispatchWorkItem?
    private var timebase: CMTimebase?

    private var container: UIView?
    private var textView: UITextView?
    private var hostView: UIView?
    private var firstFramePushed = false
    private var timer: Timer?
    private var offset: CGFloat = 0
    private var contentHeight: CGFloat = 0
    private var speed: CGFloat = 26
    private var voiceTarget: CGFloat = 0
    private var lastTick = Date()
    private let renderSize = CGSize(width: 640, height: 360)
    private let horizontalPadding: CGFloat = 18

    override init() {
        super.init()
        displayLayer.videoGravity = .resize
        // 开拍那种用法是"开完跳到微信/相机"，所以切后台时也要主动把浮窗推起来
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(appDidBackground),
                                               name: UIApplication.didEnterBackgroundNotification,
                                               object: nil)
    }

    @objc private func appDidBackground() {
        guard let c = controller, !c.isPictureInPictureActive else { return }
        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
        }
    }

    var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    // MARK: - 开关

    func start(attributed: NSAttributedString, speed: CGFloat) {
        guard isSupported else {
            message = "这台设备不支持画中画悬浮窗"
            return
        }

        let session = AVAudioSession.sharedInstance()
        if voiceMode {
            // 和 AI 语速抢同一个音频通道：边录边放，不然开悬浮窗就把识别顶掉
            try? session.setCategory(.playAndRecord,
                                     mode: .measurement,
                                     options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        } else {
            try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        }
        try? session.setActive(true)

        layout(attributed: attributed)
        offset = 0
        voiceTarget = 0
        self.speed = speed
        playing = true
        message = ""
        firstFramePushed = false
        applyBackdrop()
        setupTimebase()
        attachHost()

        buildController()
        // 先推几帧，让显示层有有效图像，否则画中画就绪不了
        drawFrame()
        drawFrame()

        startTimer()
        beginStartFlow()
    }

    /// 画中画的显示层必须挂在真实窗口上，不能挂 SwiftUI 视图里（面板一收就被重建摘掉）。
    /// 这里挂到 keyWindow 底部，640×360、alpha 0.02，肉眼基本看不见。
    private func attachHost() {
        if let v = hostView, v.window != nil { return }

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let win = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else { return }

        let size = renderSize
        let originY = max(0, win.bounds.height - size.height)
        let v = UIView(frame: CGRect(x: 0, y: originY, width: size.width, height: size.height))
        v.backgroundColor = .clear
        v.isUserInteractionEnabled = false
        v.clipsToBounds = true
        v.alpha = 0.02
        displayLayer.frame = CGRect(origin: .zero, size: size)
        v.layer.addSublayer(displayLayer)
        win.addSubview(v)
        hostView = v
    }

    func stop() {
        possibleObs?.invalidate()
        possibleObs = nil
        startDeadline?.cancel()
        startDeadline = nil
        controller?.stopPictureInPicture()
        stopTimer()
        active = false
        starting = false
        playing = false
        voiceMode = false
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    func togglePlay() {
        playing.toggle()
        lastTick = Date()
    }

    /// 底色 / 字号变了以后换内容，滚动位置按比例保留
    func updateAttributed(_ attributed: NSAttributedString) {
        guard container != nil, contentHeight > 0 else { return }
        let ratio = offset / contentHeight
        layout(attributed: attributed)
        offset = min(maxOffset, max(0, ratio * contentHeight))
        applyBackdrop()
        drawFrame()
    }

    /// AI语速的进度（0…1），由主界面每帧喂进来
    func setProgress(_ progress: CGFloat) {
        voiceTarget = min(max(progress, 0), 1)
    }

    // MARK: - 画中画就位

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

    private func buildController() {
        possibleObs?.invalidate()
        possibleObs = nil

        if controller != nil {
            controller?.delegate = nil
            controller = nil
        }

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        controller = c
    }

    private func beginStartFlow() {
        starting = true
        startDeadline?.cancel()

        guard let c = controller else {
            starting = false
            message = "画中画控制器创建失败"
            return
        }

        if c.isPictureInPicturePossible {
            c.startPictureInPicture()
            return
        }

        // 等它变成可启动再开，通常一两帧之后就好
        possibleObs = c.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
            guard let self = self else { return }
            guard ctrl.isPictureInPicturePossible else { return }
            self.possibleObs?.invalidate()
            self.possibleObs = nil
            self.startDeadline?.cancel()
            self.startDeadline = nil
            ctrl.startPictureInPicture()
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            guard !self.active else { return }
            self.starting = false
            let possible = self.controller?.isPictureInPicturePossible ?? false
            self.message = possible
                ? "画中画被系统拦住了，去 设置 → 通用 → 画中画 确认已开启"
                : "画中画没就绪：确认 App 在前台、系统画中画已开启"
        }
        startDeadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    // MARK: - 底色

    private func applyBackdrop() {
        container?.backgroundColor = backdrop == .transparent ? .clear : backdrop.uiColor
        textView?.backgroundColor = .clear
        drawFrame()
    }

    // MARK: - 排版

    private func layout(attributed: NSAttributedString) {
        let box = UIView(frame: CGRect(origin: .zero, size: renderSize))
        box.backgroundColor = backdrop == .transparent ? .clear : backdrop.uiColor

        let width = renderSize.width - horizontalPadding * 2
        let tv = UITextView(frame: CGRect(x: horizontalPadding, y: 0, width: width, height: 100))
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.isUserInteractionEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.attributedText = attributed

        let fitted = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        tv.frame = CGRect(x: horizontalPadding, y: 0, width: width, height: max(fitted.height, renderSize.height))
        box.addSubview(tv)
        box.layoutIfNeeded()
        tv.layoutIfNeeded()

        container = box
        textView = tv
        contentHeight = max(fitted.height, renderSize.height)
    }

    private var maxOffset: CGFloat {
        max(0, contentHeight - renderSize.height * 0.18)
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
        let now = Date()
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now
        guard dt > 0, dt < 0.5 else { return }

        if voiceMode {
            // 和开拍 AI 语速一致：念到的那一行平滑走到偏上位置，停口就停
            let aim = voiceTarget * contentHeight - renderSize.height * 0.30
            let target = min(max(0, aim), maxOffset)
            let diff = target - offset
            if abs(diff) > 0.6 {
                offset = min(maxOffset, max(0, offset + diff * min(1, CGFloat(dt) * 4)))
            }
        } else if playing {
            offset = min(offset + speed * 0.55 * CGFloat(dt), maxOffset)
            if offset >= maxOffset - 0.5 {
                playing = false
            }
        }
        drawFrame()
    }

    // MARK: - 出帧

    private func drawFrame() {
        guard let box = container, let tv = textView else { return }
        tv.frame.origin.y = -offset

        guard let buffer = makePixelBuffer() else { return }
        fill(buffer, with: box)

        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        guard displayLayer.status != .failed else { return }

        guard let sampleBuffer = makeSampleBuffer(buffer) else { return }

        // 第一帧必须硬推：isReadyForMoreMediaData 在刚建立时是 false，
        // 用它当闸门会导致一帧都进不去，画中画永远不就绪。
        if firstFramePushed && !displayLayer.isReadyForMoreMediaData { return }
        displayLayer.enqueue(sampleBuffer)
        firstFramePushed = true
    }

    private func fill(_ buffer: CVPixelBuffer, with box: UIView) {
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer),
           let ctx = CGContext(data: base,
                               width: Int(renderSize.width),
                               height: Int(renderSize.height),
                               bitsPerComponent: 8,
                               bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {

            let full = CGRect(origin: .zero, size: renderSize)
            ctx.clear(full)
            if backdrop != .transparent {
                ctx.setFillColor(backdrop.uiColor.cgColor)
                ctx.fill(full)
            }

            UIGraphicsPushContext(ctx)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: renderSize.height)
            ctx.scaleBy(x: 1, y: -1)
            box.layer.render(in: ctx)
            ctx.restoreGState()
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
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
        guard let formatDescription = format else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 24),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)

        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                 imageBuffer: pixelBuffer,
                                                 formatDescription: formatDescription,
                                                 sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sampleBuffer = sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let list = attachments as NSArray
            if let first = list.firstObject as? NSMutableDictionary {
                first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
            }
        }
        return sampleBuffer
    }
}

// MARK: - 画中画回调

extension PiPPrompter: AVPictureInPictureControllerDelegate {

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        active = true
        starting = false
        startDeadline?.cancel()
        startDeadline = nil
        possibleObs?.invalidate()
        possibleObs = nil
        message = ""
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        active = false
        starting = false
        stopTimer()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        message = "悬浮窗没起来：\(error.localizedDescription)"
        active = false
        starting = false
        stopTimer()
    }
}

extension PiPPrompter: AVPictureInPictureSampleBufferPlaybackDelegate {

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        self.playing = playing
        lastTick = Date()
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        !playing
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {
        // 系统调整窗口大小，无需处理
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion completionHandler: @escaping () -> Void) {
        let delta = CGFloat(skipInterval.seconds) * speed * 3
        offset = min(max(0, offset + delta), maxOffset)
        lastTick = Date()
        drawFrame()
        completionHandler()
    }
}
