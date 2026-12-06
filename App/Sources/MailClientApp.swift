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
            CommandMenu("Message") {
                Button("Archive") { model.perform(.archive, on: model.selectedIds) }
                    .keyboardShortcut("a", modifiers: [.command, .control])
                Button("Move to Trash") { model.perform(.trash, on: model.selectedIds) }
                    .keyboardShortcut(.delete, modifiers: [.command])
                Divider()
                Button(model.selectedMessage?.isRead == false ? "Mark as Read" : "Mark as Unread") { model.toggleRead() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Button(model.selectedMessage?.isFlagged == true ? "Unflag" : "Flag") { model.toggleFlag() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            #if DEBUG
            CommandMenu("Debug") {
                Button("Load Sample Data") { model.loadSampleData() }
            }
            #endif
        }
    }
}
