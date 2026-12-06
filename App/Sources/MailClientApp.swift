import SwiftUI

@main
struct MailClientApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .frame(minWidth: 960, minHeight: 600)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Sync All Accounts") { model.syncAll() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            #if DEBUG
            CommandMenu("Debug") {
                Button("Load Sample Data") { model.loadSampleData() }
            }
            #endif
        }
    }
}
