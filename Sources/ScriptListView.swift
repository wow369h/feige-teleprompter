import SwiftUI
import UniformTypeIdentifiers
import CoreFoundation

struct ScriptListView: View {
    @EnvironmentObject private var store: ScriptStore

    @State private var path = NavigationPath()
    @State private var prompting: Script? = nil
    @State private var showImporter = false
    @State private var alertText: String? = nil

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.scripts.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 46, weight: .light))
                            .foregroundColor(.secondary)
                        Text("还没有话术稿")
                            .font(.headline)
                        Text("右上角＋新建，或左上角导入 txt")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(store.scripts) { script in
                            row(script)
                                .listRowBackground(Color.clear)
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                store.delete(id: store.scripts[index].id)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("提词器")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                ScriptEditorView(scriptID: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        let created = store.addNew()
                        path.append(created.id)
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: importTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { importFile(url) }
                case .failure(let error):
                    alertText = "导入失败：\(error.localizedDescription)"
                }
            }
            .alert("提示", isPresented: Binding(
                get: { alertText != nil },
                set: { if !$0 { alertText = nil } }
            )) {
                Button("好") { alertText = nil }
            } message: {
                Text(alertText ?? "")
            }
            .fullScreenCover(item: $prompting) { script in
                TeleprompterView(script: script)
            }
        }
        .tint(.white)
    }

    @ViewBuilder
    private func row(_ script: Script) -> some View {
        HStack(spacing: 10) {
            Button {
                prompting = script
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(script.title.isEmpty ? "未命名" : script.title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("\(script.charCount) 字 · \(script.lines.count) 行")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                path.append(script.id)
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 17))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderless)

            Button {
                prompting = script
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.black)
                    .padding(9)
                    .background(Circle().fill(Color.green))
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
    }

    private var importTypes: [UTType] {
        // .data 兜底：不这么放宽的话，部分机型上 docx 在文件 App 里是灰的、点不中
        var types: [UTType] = [.data, .text, .plainText]
        types.append(UTType(importedAs: "org.openxmlformats.wordprocessingml.document"))
        types.append(UTType(importedAs: "com.microsoft.word.doc"))
        if let t = UTType(filenameExtension: "docx") { types.append(t) }
        if let t = UTType(filenameExtension: "doc") { types.append(t) }
        return types
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.lowercased()
        let data = try? Data(contentsOf: url)
        let looksZip = data.map { $0.count > 4 && $0[0] == 0x50 && $0[1] == 0x4B && $0[2] == 0x03 && $0[3] == 0x04 } ?? false
        let title = url.deletingPathExtension().lastPathComponent

        // Word 文档：扩展名是 docx/doc，或文件头其实就是个 zip
        if ext == "docx" || ext == "doc" || looksZip {
            guard let data = data else {
                alertText = "读不了这个文件"
                return
            }
            if ext == "doc" && !looksZip {
                alertText = "这是老版 .doc 格式，在 Word 里「另存为」.docx 再导入"
                return
            }
            switch RichImporter.importDocx(data: data) {
            case .success(let imported):
                var script = Script(title: title, text: imported.plain)
                script.runs = imported.runs
                store.upsert(script)
                alertText = "已导入「\(title)」，\(imported.plain.count) 字。字体颜色、加粗、底色都按原文档保留了。"
            case .failure(let error):
                alertText = "导入失败：\(error.localizedDescription)"
            }
            return
        }

        guard let data = data else {
            alertText = "读不了这个文件"
            return
        }
        let text = decode(data)
        guard let content = text, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertText = "这个文件里没读到文字（可能不是 txt / Word）"
            return
        }
        let script = Script(title: title, text: content)
        store.upsert(script)
        alertText = "已导入「\(title)」，可以直接开念了"
    }

    private func decode(_ data: Data) -> String? {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let s = String(data: data, encoding: .utf16) { return s }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gbk) { return s }
        return String(data: data, encoding: .isoLatin1)
    }
}
