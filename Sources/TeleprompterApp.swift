import SwiftUI

@main
struct TeleprompterApp: App {
    @StateObject private var store = ScriptStore()

    init() {
        RunLog.setup()
        RunLog.mark("App 初始化")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .onAppear { RunLog.mark("主界面已显示，稿件 \(store.scripts.count) 篇") }
        }
    }
}
