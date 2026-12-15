import SwiftUI
import UIKit

struct ScriptEditorView: View {
    let scriptID: UUID?

    @EnvironmentObject private var store: ScriptStore
    @Environment(\.dismiss) private var dismiss

    @State private var workingID: UUID? = nil
    @State private var title: String = ""
    @State private var text: String = ""
    @State private var loaded = false

    init(scriptID: UUID?) {
        self.scriptID = scriptID
        UITextView.appearance().backgroundColor = .clear
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("话术标题", text: $title)
                .font(.system(size: 18, weight: .semibold))
                .textFieldStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            Divider()

            TextEditor(text: $text)
                .font(.system(size: 16))
                .lineSpacing(6)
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
        .navigationTitle(scriptID == nil ? "新建话术" : "编辑话术")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onDisappear { save() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("保存") {
                    save()
                    dismiss()
                }
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let id = scriptID, let script = store.scripts.first(where: { $0.id == id }) {
            workingID = id
            title = script.title
            text = script.text
        } else {
            let created = store.addNew()
            workingID = created.id
            title = created.title
            text = created.text
        }
    }

    private func save() {
        guard loaded, let id = workingID else { return }
        guard var script = store.scripts.first(where: { $0.id == id }) else { return }
        script.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        script.text = text
        script.updatedAt = Date()
        store.upsert(script)
    }
}
