import Foundation
import UIKit

/// App 自己的运行日志。
///
/// 目的很实在：闪退的时候 iOS 不给留痕迹，光靠描述没法定位。这里把每一步关键动作
/// 直接写进 App 沙盒里的 run.log（每条落盘，崩溃前最后一行不会丢），
/// 用户可以在「稿件库 → 右上角 ⋯ → 导出运行日志」把它发出来。
enum RunLog {

    private static let queue = DispatchQueue(label: "com.feige.teleprompter.runlog")
    private static var handle: FileHandle?
    private static let maxBytes = 3 * 1024 * 1024

    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("run.log")
    }

    // MARK: - 启动

    static func setup() {
        queue.sync {
            let fm = FileManager.default
            // 太大的旧日志先挪开一份，方便看上一轮
            if let size = try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? Int, size > maxBytes {
                let old = fileURL.deletingLastPathComponent().appendingPathComponent("run.prev.log")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: fileURL, to: old)
            }
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: nil)
            }
            handle = try? FileHandle(forWritingTo: fileURL)
            handle?.seekToEndOfFile()
        }

        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let dev = UIDevice.current
        log("════════ 启动 飞哥提词器 v\(ver)(\(build)) · \(dev.systemName) \(dev.systemVersion) · \(dev.model) ════════")
        installCrashHook()
    }

    // MARK: - 写日志

    static func log(_ message: String, file: String = #file, line: Int = #line) {
        let name = (file as NSString).lastPathComponent
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let stamp = formatter.string(from: Date())
        let text = "\(stamp) [\(name):\(line)] \(message)\n"

        queue.async {
            guard let data = text.data(using: .utf8) else { return }
            handle?.write(data)
            // 每条都落盘：崩溃时最后一行必须在
            try? handle?.synchronize()
        }
        #if DEBUG
        print(text, terminator: "")
        #endif
    }

    static func mark(_ message: String) { log("▶︎ \(message)") }

    // MARK: - 崩溃钩子

    private static func installCrashHook() {
        NSSetUncaughtExceptionHandler { exception in
            let info = """
            崩溃(NSException): \(exception.name.rawValue)
            原因: \(exception.reason ?? "-")
            调用栈:
            \(exception.callStackSymbols.joined(separator: "\n"))
            """
            RunLog.log(info)
            RunLog.flushNow()
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig) { s in
                RunLog.log("崩溃(信号): \(s)")
                RunLog.flushNow()
                exit(s)
            }
        }
    }

    static func flushNow() {
        queue.sync {
            try? handle?.synchronize()
        }
    }

    // MARK: - 导出

    static func exportCopy() -> URL? {
        flushNow()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("飞哥提词器-运行日志.txt")
        try? FileManager.default.removeItem(at: tmp)
        do {
            try FileManager.default.copyItem(at: fileURL, to: tmp)
            return tmp
        } catch {
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }
    }

    static func clear() {
        queue.sync {
            try? handle?.truncate(atOffset: 0)
            handle?.seekToEndOfFile()
        }
        log("（日志已清空）")
    }
}
