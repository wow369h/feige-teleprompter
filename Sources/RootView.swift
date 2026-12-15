import SwiftUI

/// 启动入口：点开 App 直接进提词界面，不再先过一层列表。
/// 没稿件时退回稿件库（导入/新建），有稿件时直接开念。
struct RootView: View {
    @EnvironmentObject private var store: ScriptStore

    @State private var showLibrary = false

    private var current: Script? {
        store.scripts.sorted { $0.updatedAt > $1.updatedAt }.first
    }

    var body: some View {
        Group {
            if let script = current {
                TeleprompterView(script: script,
                                 onOpenLibrary: { showLibrary = true },
                                 onExit: { showLibrary = true })
                    .id(script.id)
            } else {
                ScriptListView()
            }
        }
        .sheet(isPresented: $showLibrary) {
            ScriptListView().environmentObject(store)
        }
    }
}
