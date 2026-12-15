import Foundation
import SwiftUI

// 一篇话术稿
struct Script: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = ""
    var text: String = ""
    var runs: [RichRun]? = nil      // Word 导入时保留的样式，纯文本稿为 nil
    var updatedAt: Date = Date()

    var charCount: Int { text.count }

    /// 是否是带格式（Word/RTF 导入）的稿件
    var isRich: Bool { !(runs?.isEmpty ?? true) }

    // 按行拆分，空行保留（提词时用来停顿）
    var lines: [String] {
        text.components(separatedBy: "\n")
    }
}

// 话术稿仓库：存在 App 沙盒 Documents/scripts.json
final class ScriptStore: ObservableObject {
    @Published var scripts: [Script] = []

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("scripts.json")
    }

    init() {
        load()
        if scripts.isEmpty {
            scripts = [ScriptStore.sample]
            save()
        }
    }

    static var sample: Script {
        Script(
            title: "使用说明",
            text: """
            欢迎使用飞哥（悠哉）AI 跟读提词器 iOS 版。

            一、导入话术
            点左上角「下载」图标：可以选 txt，也可以直接选 Word 文档（.docx）。
            Word 里的字体颜色、加粗、字体底色都会原样保留到提词界面。
            老版 .doc 请先在 Word 里另存为 .docx。

            二、开始提词
            点某篇标题就开始全屏提词，文稿自动往上滚。

            三、手势
            单击屏幕：开始 / 暂停。
            上下拖动：手动调位置。
            双击：回到开头。
            右上角小图标：字号、速度、镜像、语音跟读。

            四、语音跟读
            打开「语音跟读」并允许麦克风和语音识别，你念到哪，文稿就滚到哪。
            """
        )
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        guard let list = try? JSONDecoder().decode([Script].self, from: data) else { return }
        scripts = list
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        guard let data = try? encoder.encode(scripts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    func upsert(_ script: Script) {
        if let index = scripts.firstIndex(where: { $0.id == script.id }) {
            scripts[index] = script
        } else {
            scripts.append(script)
        }
        save()
    }

    func addNew() -> Script {
        let script = Script(title: "新话术", text: "")
        scripts.insert(script, at: 0)
        save()
        return script
    }

    func delete(id: UUID) {
        scripts.removeAll { $0.id == id }
        save()
    }
}
