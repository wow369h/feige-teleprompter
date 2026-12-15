import Foundation
import AVFoundation
import Speech

/// 语音跟读：听你念，算出念到全篇的百分之几，交给提词界面换算成滚动位置。
/// 不用 async/await、不标 @MainActor，最大兼容老版本 Xcode。
final class SpeechFollower: ObservableObject {

    @Published var progress: Double = 0        // 0...1
    @Published var running: Bool = false
    @Published var statusText: String = "未开启"
    @Published var heardText: String = ""

    private var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()
    private var tapInstalled = false
    private var restartCount = 0
    private var wanted = false
    /// 悬浮窗占着播放通道时置 true，改成边录边放，否则会互相顶掉
    var sharesAudioSession = false
    /// 设置里的「识别语言」
    var language: SpeechLanguage = .chinese

    // 去掉空白和标点后的全文，以及每个字在原文里的位置
    private var flat: [Character] = []
    private var map: [Int] = []
    private var cursor: Int = 0
    private var totalChars: Int = 1

    // MARK: - 文稿

    /// 中英文都吃：中文稿用中文识别器（夹英文也认），英文占多数时换英文识别器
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
        if let r = SFSpeechRecognizer(locale: Locale(identifier: identifier)) {
            return r
        }
        return SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    }

    func load(_ text: String) {
        var chars: [Character] = []
        var indexMap: [Int] = []
        var position = 0
        for ch in text {
            if !ch.isWhitespace && !ch.isPunctuation && ch != "\n" {
                chars.append(ch)
                indexMap.append(position)
            }
            position += 1
        }
        flat = chars
        map = indexMap
        totalChars = max(1, position)
        cursor = 0
        progress = 0
        heardText = ""
    }

    // MARK: - 开关

    func start(_ text: String) {
        stop()
        load(text)
        // 按设置里的识别语言来：普通话 zh-CN / 英语 en-US
        if let picked = SFSpeechRecognizer(locale: Locale(identifier: language.locale)) {
            recognizer = picked
        } else if let fallback = Self.pickRecognizer(for: text) {
            recognizer = fallback
        }
        wanted = true
        running = true
        restartCount = 0
        statusText = "正在申请麦克风…"

        SFSpeechRecognizer.requestAuthorization { auth in
            DispatchQueue.main.async {
                guard auth == .authorized else {
                    self.running = false
                    self.wanted = false
                    self.statusText = "语音识别未授权：设置 → 隐私 → 语音识别"
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self.running = false
                            self.wanted = false
                            self.statusText = "麦克风未授权：设置 → 隐私 → 麦克风"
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
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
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

    private func match(_ text: String) {
        let needle = strip(text)
        guard needle.count >= 2, !flat.isEmpty else { return }
        let tail = Array(needle.suffix(10))

        let from = max(0, cursor - 24)
        let to = min(flat.count, from + 520)
        guard to > from else { return }

        let window = Array(flat[from..<to])
        if let found = Self.find(in: window, needle: tail) {
            let newCursor = from + found + tail.count
            if newCursor > cursor { cursor = newCursor }
        } else if let found = Self.find(in: window, needle: Array(needle.suffix(5))) {
            let newCursor = from + found + 5
            if newCursor > cursor { cursor = newCursor }
        }

        let safe = min(max(cursor, 0), map.count - 1)
        guard safe >= 0, !map.isEmpty else { return }
        let raw = map[safe]
        progress = min(1, max(0, Double(raw) / Double(totalChars)))
    }

    private func strip(_ s: String) -> [Character] {
        var out: [Character] = []
        for ch in s where !ch.isWhitespace && !ch.isPunctuation && ch != "\n" {
            out.append(ch)
        }
        return out
    }

    private static func find(in hay: [Character], needle: [Character]) -> Int? {
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        let limit = hay.count - needle.count
        var i = 0
        while i <= limit {
            var matched = true
            var j = 0
            while j < needle.count {
                if hay[i + j] != needle[j] {
                    matched = false
                    break
                }
                j += 1
            }
            if matched { return i }
            i += 1
        }
        return nil
    }
}
