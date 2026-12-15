import SwiftUI

struct ScriptEditorView: View {
    let scriptID: UUID

    @EnvironmentObject private var store: ScriptStore
    @Environment(\.dismiss) private var dismiss

    @State private var title: String = ""
    @State private var text: String = ""
    @State private var loaded = false
    @State private var plainMode = false
    @State private var preview: NSAttributedString? = nil

    private var current: Script? {
        store.scripts.first(where: { $0.id == scriptID })
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("话术标题", text: $title)
                .font(.system(size: 18, weight: .semibold))
                .textFieldStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            if let rich = preview, !plainMode {
                ScrollView {
                    RichTextRender(attributed: rich)
                        .padding(16)
                }
                .background(Color.black)

                HStack(spacing: 10) {
                    Text("Word 原格式已保留")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("改文字（会丢格式）") {
                        plainMode = true
                        if var script = current {
                            script.runs = nil
                            script.updatedAt = Date()
                            store.upsert(script)
                        }
                        preview = nil
                    }
                    .font(.caption)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            } else {
                TextEditor(text: $text)
                    .font(.system(size: 16))
                    .lineSpacing(6)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                HStack {
                    Text("\(text.count) 字")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("每段一行，空行＝停顿")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .navigationTitle("编辑话术")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            if let script = current {
                title = script.title
                text = script.text
                if let runs = script.runs, !runs.isEmpty {
                    preview = RichTextBuilder.build(runs: runs,
                                                    fontSize: 28,
                                                    lineSpacing: 12,
                                                    invertDark: true)
                }
            }
            loaded = true
        }
        .onDisappear { save() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    save()
                    dismiss()
                }
            }
        }
    }

    private func save() {
        guard loaded else { return }
        guard var script = store.scripts.first(where: { $0.id == scriptID }) else { return }
        script.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // 当前显示的是纯文本编辑器时，编辑器里的东西就是正文。
        // （之前只在"点过改文字"后才写回，新建/粘贴的稿子保存下来是 0 字）
        if preview == nil {
            script.text = text
            if plainMode { script.runs = nil }
        }
        script.updatedAt = Date()
        store.upsert(script)
    }
}
