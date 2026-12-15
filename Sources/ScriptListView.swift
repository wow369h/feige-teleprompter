import SwiftUI
import UniformTypeIdentifiers
import CoreFoundation

/// 稿件库：导入 Word / txt，选一篇开念
struct ScriptListView: View {
    @EnvironmentObject private var store: ScriptStore

    @State private var path = NavigationPath()
    @State private var prompting: Script? = nil
    @State private var showPicker = false
    @State private var showInbox = false
    @State private var alertText: String? = nil
    @State private var busyText: String? = nil
    @State private var logShare: SharedFile? = nil
    @State private var confirmClearLog = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.scripts.isEmpty {
                    emptyView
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
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("飞哥提词器")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                ScriptEditorView(scriptID: id)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            showPicker = true
                        } label: {
                            Label("从「文件」里选 Word / txt", systemImage: "folder")
                        }
                        Button {
                            showInbox = true
                        } label: {
                            Label("从 App 文件夹里选", systemImage: "doc.on.doc")
                        }
                        Button {
                            addFromPasteboard()
                        } label: {
                            Label("从剪贴板粘贴文字", systemImage: "doc.on.clipboard")
                        }
                        Divider()
                        Button {
                            if let url = RunLog.exportCopy() {
                                logShare = SharedFile(url: url)
                            } else {
                                alertText = "还没有日志内容"
                            }
                        } label: {
                            Label("导出运行日志", systemImage: "ladybug")
                        }
                        Button(role: .destructive) {
                            confirmClearLog = true
                        } label: {
                            Label("清空日志", systemImage: "trash")
                        }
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
                isPresented: $showPicker,
                allowedContentTypes: [.item],     // .item：docx 在文件 App 里任何机型都不会变灰
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { load(url: url) }
                case .failure(let error):
                    alertText = "打开失败：\(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showInbox) {
                InboxPicker { url in
                    showInbox = false
                    load(url: url)
                }
            }
            .overlay {
                if let busy = busyText {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(busy).font(.footnote)
                    }
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.8)))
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
            .background(
                Color.clear
                    .sheet(item: $logShare) { file in
                        ShareSheet(items: [file.url])
                    }
                    .alert("清空日志？", isPresented: $confirmClearLog) {
                        Button("清空", role: .destructive) { RunLog.clear() }
                        Button("取消", role: .cancel) { }
                    } message: {
                        Text("只会删掉 App 自己的运行记录，不影响稿件")
                    }
            )
        }
        .tint(.white)
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 46, weight: .light))
                .foregroundColor(.secondary)
            Text("还没有话术稿")
                .font(.headline)
            Text("左上角导入 Word 文档，字体、颜色、加粗、底色都按原样保留")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    HStack(spacing: 6) {
                        Text("\(script.charCount) 字")
                        if script.isRich {
                            Text("带格式")
                                .foregroundColor(.green.opacity(0.9))
                        }
                    }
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

    // MARK: - 导入

    private func load(url: URL) {
        RunLog.mark("选文件：\(url.lastPathComponent)")
        busyText = "正在读「\(url.lastPathComponent)」…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = DocInbox.read(url: url)
            let ext = url.pathExtension.lowercased()
            DispatchQueue.main.async {
                busyText = nil
                guard let file = result else {
                    alertText = "读不了这个文件。\n如果是 iCloud 上的，先在「文件」里点一下让它下载完；也可以把它拷进 App 文件夹再来。"
                    return
                }
                ingest(name: file.name, data: file.data, ext: ext)
            }
        }
    }

    private func ingest(name: String, data: Data, ext: String) {
        let zip = DocInbox.isZip(data)
        let isWord = ext == "docx" || ext == "doc" || zip

        if isWord {
            if !zip && DocInbox.isOldDoc(data) {
                alertText = "这是 Word 97-2003 的老 .doc 格式，手机这边解不了。\n在 Word 里「另存为」.docx 再导入就行。"
                return
            }
            guard zip else {
                alertText = "这个文件不是标准的 .docx。\n可以在 Word / WPS 里重新「另存为」.docx 再试。"
                return
            }
            switch RichImporter.importDocx(data: data) {
            case .success(let imported):
                var script = Script(title: name, text: imported.plain)
                script.runs = imported.runs
                store.upsert(script)
                RunLog.mark("导入 docx 成功：\(name) \(imported.plain.count) 字 runs=\(imported.runs?.count ?? 0)")
                alertText = "已导入「\(name)」，\(imported.plain.count) 字。\n字体、字色、加粗、底色都按文档原样保留了。"
            case .failure(let error):
                RunLog.log("docx 解析失败：\(error.localizedDescription)")
                alertText = "Word 解析失败：\(error.localizedDescription)"
            }
            return
        }

        guard let text = decode(data),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertText = "这个文件里没读到文字（不是 Word / txt？）"
            return
        }
        let script = Script(title: name, text: text)
        store.upsert(script)
        RunLog.mark("导入纯文本成功：\(name) \(text.count) 字")
        alertText = "已导入「\(name)」，可以直接开念了"
    }

    private func addFromPasteboard() {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertText = "剪贴板里没有文字"
            return
        }
        let script = Script(title: "粘贴的稿子 \(store.scripts.count + 1)", text: text)
        store.upsert(script)
        alertText = "已粘贴进来，\(text.count) 字"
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

/// App 文件夹里的文档（文件 App 里能看到的「飞哥提词器」目录 + 分享进来的 Inbox）
struct InboxPicker: View {
    @Environment(\.dismiss) private var dismiss
    var onPick: (URL) -> Void

    @State private var files: [(url: URL, size: Int)] = []

    var body: some View {
        NavigationStack {
            List {
                if files.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("App 文件夹里还没有文档")
                            .font(.headline)
                        Text("打开系统「文件」App → 我的 iPhone（或「我的 iPod touch」）→ 飞哥提词器，把 Word 文档拖进去，再回来这里就能看到。")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 10)
                }
                ForEach(files, id: \.url) { item in
                    Button {
                        onPick(item.url)
                    } label: {
                        HStack {
                            Image(systemName: item.url.pathExtension.lowercased() == "docx" ? "doc.richtext" : "doc.text")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.url.lastPathComponent).font(.system(size: 15))
                                Text("\(max(1, item.size / 1024)) KB")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("App 文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { files = DocInbox.localDocuments() }
        }
    }
}

// MARK: - 日志导出

struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}

