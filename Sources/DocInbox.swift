import Foundation
import UIKit

/// 手机上找 Word 文档这件事，iOS 有几种完全不同的来源，这里统一兜住：
/// 1) 文件 App / iCloud 云盘 / 微信里的文件（要文件协调器，未下载的要先拉下来）
/// 2) 直接拷进 App 的「文稿」目录（UIFileSharingEnabled 打开后，文件 App 里能看到「飞哥提词器」）
/// 3) 别的 App 用「用其他应用打开」丢进来的 Inbox
enum DocInbox {

    static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var inboxURL: URL {
        documentsURL.appendingPathComponent("Inbox")
    }

    static let textExtensions: Set<String> = ["docx", "doc", "txt", "md", "text", "rtf", "csv"]
    static let skipExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "mp4", "mov", "mp3", "m4a", "zip", "ipa"]

    /// App 自己能直接看到的文档（拷进来的 + 分享进来的）
    /// 微信 / QQ 传过来的 Word 经常没有扩展名或者被改名，所以不按扩展名死筛，只排除图片视频这类。
    static func localDocuments() -> [(url: URL, size: Int)] {
        let fm = FileManager.default
        var out: [(URL, Int)] = []
        for dir in [documentsURL, inboxURL] {
            guard let list = try? fm.contentsOfDirectory(at: dir,
                                                         includingPropertiesForKeys: [.fileSizeKey],
                                                         options: [.skipsHiddenFiles]) else { continue }
            for url in list {
                guard !skipExtensions.contains(url.pathExtension.lowercased()) else { continue }
                guard !url.lastPathComponent.hasPrefix("导入_") else { continue }
                guard !url.lastPathComponent.hasPrefix(".") else { continue }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                out.append((url, size))
            }
        }
        return out.sorted { $0.0.lastPathComponent < $1.0.lastPathComponent }
    }

    /// 读外部选来的文件。
    /// iCloud 上的文件在本地往往只是个占位符，直接 Data(contentsOf:) 会失败，
    /// 必须先用 NSFileCoordinator 协调，系统才会把它下下来。
    static func read(url: URL) -> (name: String, data: Data)? {
        let name = url.deletingPathExtension().lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var coordinated: Data?
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            coordinated = try? Data(contentsOf: readURL)
        }
        if let d = coordinated, !d.isEmpty { return (name, d) }

        if let d = try? Data(contentsOf: url), !d.isEmpty { return (name, d) }

        // 有些第三方文件 Provider 只给拷贝权限，先落到自己沙盒再读
        let dest = documentsURL.appendingPathComponent("导入_" + url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil,
           let d = try? Data(contentsOf: dest), !d.isEmpty {
            return (name, d)
        }
        return nil
    }

    static func isZip(_ data: Data) -> Bool {
        data.count > 4 && data[0] == 0x50 && data[1] == 0x4B
    }

    /// 老版 Word（Word 97-2003）是 OLE 复合文档，头固定 D0 CF 11 E0
    static func isOldDoc(_ data: Data) -> Bool {
        data.count > 8 && data[0] == 0xD0 && data[1] == 0xCF && data[2] == 0x11 && data[3] == 0xE0
    }
}
