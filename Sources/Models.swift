import Foundation
import SwiftUI

// 一篇话术稿
struct Script: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var title: String = ""
    var text: String = ""
    var updatedAt: Date = Date()

    var charCount: Int { text.count }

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
            点左上角「下载」图标，选一个 txt 文件；或者在列表里点「＋」新建，把话术粘进去。中文 UTF-8 和 GBK 的 txt 都能读。

            二、开始提词
            点某篇标题就开始全屏提词，文稿自动往上滚。

            三、手势
            单击屏幕：开始 / 暂停。
            上下拖动：手动调位置。
            双击：回到开头。
            右上角小图标：字号、速度、镜像、语音跟读。

            四、语音跟读
            打开「语音跟读」并允许麦克风和语音识别，你念到哪，文稿就滚到哪；念停它就停在原行。第一次会跳系统授权弹窗。

            五、说明
            这是原生 iOS 版，和 Windows 上的 exe 不通用，话术稿需要各自导入一份。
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
