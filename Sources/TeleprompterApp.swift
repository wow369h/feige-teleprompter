import SwiftUI

@main
struct TeleprompterApp: App {
    @StateObject private var store = ScriptStore()

    var body: some Scene {
        WindowGroup {
            ScriptListView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
