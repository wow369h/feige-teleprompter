import SwiftUI
import UniformTypeIdentifiers
import CoreFoundation

struct ScriptListView: View {
    @EnvironmentObject private var store: ScriptStore

    @State private var prompting: Script? = nil
    @State private var showImporter = false
    @State private var alertText: String? = nil

    var body: some View {
        NavigationView {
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
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink(destination: ScriptEditorView(scriptID: nil)) {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.plainText, .text],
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
        .navigationViewStyle(.stack)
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

            NavigationLink(destination: ScriptEditorView(scriptID: script.id)) {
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

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let data = try? Data(contentsOf: url) else {
            alertText = "读不了这个文件"
            return
        }
        let text = decode(data)
        guard let content = text, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertText = "这个文件里没读到文字（可能不是 txt）"
            return
        }
        let title = url.deletingPathExtension().lastPathComponent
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
