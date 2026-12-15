import Foundation
import AVFoundation
import Speech

/// 语音跟读：听你念，算出念到全篇的百分之几，交给提词界面换算成滚动位置。
///
/// 对位算法参照 Teleprompter.com（提词器 13.2.3）的做法重写：
/// 它那边是一套 `SpeechTextMatching` 家族——按语言把稿子和识别结果都切成 token
/// （中文一字一个、英文一词一个），再在当前位置附近做窗口内的近似匹配，
/// 不用精确子串。这样念错一个字、识别漏一个字都不至于彻底跟不上。
/// 另外它有一层"序列闸门"（SpeechTranscriptSequenceGate），位置只能稳步往前走、
/// 只在很短的范围内允许回头纠正，防止识别结果抖一下就跳半屏。
final class SpeechFollower: ObservableObject {

    @Published var progress: Double = 0        // 0...1
    @Published var running: Bool = false
    @Published var statusText: String = "未开启"
    @Published var heardText: String = ""

    /// 悬浮窗占着播放通道时置 true，改成边录边放，否则会互相顶掉
    var sharesAudioSession = false
    /// 设置里的「识别语言」
    var language: SpeechLanguage = .chinese

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var restartCount = 0
    private var wanted = false
    private var lastMatchAt = Date.distantPast

    // 稿子切成 token：中文一字一个、英文/数字一个词一个
    private var tokens: [String] = []
    private var tokenPos: [Int] = []      // 每个 token 在原文里的字符下标
    private var totalChars: Int = 1
    private var cursor: Int = 0           // 已经读到第几个 token

    // MARK: - 文稿

    static func pickRecognizer(for text: String) -> SFSpeechRecognizer? {
        var han = 0
        var latin = 0
        for u in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(u.value) {
                han += 1
            } else if u.isASCII && CharacterSet.letters.contains(u) {
                latin += 1
            }
        }
        let identifier = (latin > han) ? "en-US" : "zh-CN"
        return SFSpeechRecognizer(locale: Locale(identifier: identifier))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    }

    func load(_ text: String) {
        let built = Self.tokenize(text)
        tokens = built.0
        tokenPos = built.1
        totalChars = max(1, text.count)
        cursor = 0
        progress = 0
        heardText = ""
        RunLog.log("跟读载入：\(text.count) 字，切出 \(tokens.count) 个词块")
    }

    /// 把文字切成可比对的 token。中文按单字（识别器对中文的粒度就是字），英文按词。
    private static func tokenize(_ text: String) -> ([String], [Int]) {
        var toks: [String] = []
        var pos: [Int] = []
        var word = ""
        var wordStart = 0
        var index = 0

        for ch in text {
            let isLatin = ch.isASCII && (ch.isLetter || ch.isNumber)
            if isLatin {
                if word.isEmpty { wordStart = index }
                word.append(ch)
            } else {
                if !word.isEmpty {
                    toks.append(word.lowercased())
                    pos.append(wordStart)
                    word = ""
                }
                if isHan(ch) {
                    toks.append(String(ch))
                    pos.append(index)
                }
            }
            index += 1
        }
        if !word.isEmpty {
            toks.append(word.lowercased())
            pos.append(wordStart)
        }
        return (toks, pos)
    }

    private static func isHan(_ ch: Character) -> Bool {
        for u in ch.unicodeScalars {
            if (0x4E00...0x9FFF).contains(u.value) { return true }
        }
        return false
    }

    // MARK: - 开关

    /// 用户手动拖到哪里，就把跟读基准挪到哪里：之后再按识别结果继续往前，
    /// 不会过两秒又把画面拉回原来的位置
    func seek(to value: Double) {
        guard !tokens.isEmpty else { return }
        let p = min(1, max(0, value))
        cursor = min(tokens.count, max(0, Int(Double(tokens.count) * p)))
        let index = min(max(cursor - 1, 0), tokenPos.count - 1)
        let raw = tokenPos.isEmpty ? 0 : tokenPos[index]
        progress = min(1, max(0, Double(raw) / Double(totalChars)))
        RunLog.log("用户拖到 \(Int(p * 100))%，跟读基准已同步")
    }

    func start(_ text: String) {
        stop()
        load(text)

        var picked = SFSpeechRecognizer(locale: Locale(identifier: language.locale))
        if picked == nil { picked = Self.pickRecognizer(for: text) }
        recognizer = picked
        wanted = true
        running = true
        restartCount = 0
        statusText = "正在申请麦克风…"
        RunLog.mark("跟读开启，识别器 \(picked?.locale.identifier ?? "无")")

        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async {
                guard auth == .authorized else {
                    self.running = false
                    self.wanted = false
                    self.statusText = "语音识别未授权：设置 → 隐私 → 语音识别"
                    RunLog.log("语音识别未授权 raw=\(auth.rawValue)")
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self.running = false
                            self.wanted = false
                            self.statusText = "麦克风未授权：设置 → 隐私 → 麦克风"
                            RunLog.log("麦克风未授权")
                            return
                        }
                        self.begin()
                    }
                }
            }
        }
    }

    func stop() {
        wanted = false
        running = false
        teardownAudio()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        statusText = "已停止"
    }

    // MARK: - 识别

    private func begin() {
        guard wanted else { return }
        guard let rec = recognizer else {
            running = false
            statusText = "这台设备没有中文识别器"
            return
        }
        guard rec.isAvailable else {
            running = false
            statusText = "识别服务不可用（检查网络后再开一次）"
            RunLog.log("识别服务不可用")
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            if sharesAudioSession {
                try session.setCategory(.playAndRecord,
                                        mode: .measurement,
                                        options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            } else {
                try session.setCategory(.record, mode: .measurement, options: [])
            }
            try session.setActive(true, options: [])
        } catch {
            running = false
            statusText = "音频通道打不开"
            RunLog.log("识别音频通道失败：\(error.localizedDescription)")
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if #available(iOS 13.0, *) {
            // 只记一笔：真机能不能本机识别。不强制打开，中文模型没下载的机型会直接失败
            RunLog.log("本机识别可用=\(rec.supportsOnDeviceRecognition)")
        }
        request = req

        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        if format.sampleRate <= 0 {
            running = false
            statusText = "没检测到麦克风"
            return
        }
        if tapInstalled {
            input.removeTap(onBus: 0)
            tapInstalled = false
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            req.append(buffer)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            running = false
            statusText = "麦克风启动失败"
            RunLog.log("engine.start 失败：\(error.localizedDescription)")
            return
        }

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            if let result = result {
                let text = result.bestTranscription.formattedString
                DispatchQueue.main.async {
                    self.heardText = text
                    self.match(text)
                }
            }
            if error != nil || (result?.isFinal ?? false) {
                DispatchQueue.main.async {
                    self.scheduleRestart()
                }
            }
        }

        running = true
        statusText = "跟读中"
    }

    private func scheduleRestart() {
        guard wanted else { return }
        restartCount += 1
        if restartCount > 80 {
            running = false
            wanted = false
            statusText = "跟读已停止（重启次数过多）"
            teardownAudio()
            RunLog.log("跟读重启过多，放弃")
            return
        }
        teardownAudio()
        statusText = "接着听…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard self.wanted else { return }
            self.begin()
        }
    }

    private func teardownAudio() {
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
    }

    // MARK: - 对位

    /// 一次对位：拿识别结果的末尾一小段，在当前位置附近找最像的地方
    private func match(_ text: String) {
        guard !tokens.isEmpty else { return }
        let spoken = Self.tokenize(text).0
        guard spoken.count >= 3 else { return }

        // 只取尾巴 12 个词块：partial 结果前面部分早就念完了，越长越容易带错
        let needle = Array(spoken.suffix(12))

        let from = max(0, cursor - 120)
        let upper = min(tokens.count, cursor + 1200)
        guard upper - from >= needle.count else { return }

        var bestScore = 0.0
        var bestIndex = -1
        var i = from
        let lastStart = upper - needle.count
        while i <= lastStart {
            let s = Self.score(hay: tokens, at: i, needle: needle)
            if s > bestScore {
                bestScore = s
                bestIndex = i
            }
            i += 1
        }

        guard bestIndex >= 0, bestScore >= 0.55 else {
            return
        }

        let proposed = bestIndex + needle.count
        // 序列闸门：往前不设限（念到哪跟到哪），回头只允许很小的范围用来纠错
        if proposed > cursor {
            cursor = proposed
        } else if cursor - proposed <= 90 {
            cursor = proposed
        } else {
            return
        }

        let index = min(max(cursor - 1, 0), tokenPos.count - 1)
        let raw = tokenPos.isEmpty ? 0 : tokenPos[index]
        let newProgress = min(1, max(0, Double(raw) / Double(totalChars)))
        if abs(newProgress - progress) > 0.001 {
            progress = newProgress
        }

        // 只在跳得多的时候记一条，免得日志刷屏
        let now = Date()
        if now.timeIntervalSince(lastMatchAt) > 2 {
            lastMatchAt = now
            RunLog.log("跟读对位 \(Int(newProgress * 100))% 得分 \(String(format: "%.2f", bestScore)) 窗口 \(from)~\(lastStart)")
        }
    }

    /// 相似度：完全一致算 1，英文词前缀相同算 0.3，中文单字不同直接 0
    private static func score(hay: [String], at index: Int, needle: [String]) -> Double {
        var hit = 0.0
        var k = 0
        while k < needle.count {
            let a = hay[index + k]
            let b = needle[k]
            if a == b {
                hit += 1
            } else if a.count > 1 && b.count > 1 && a.hasPrefix(String(b.prefix(1))) {
                hit += 0.3
            }
            k += 1
        }
        return hit / Double(needle.count)
    }
}
