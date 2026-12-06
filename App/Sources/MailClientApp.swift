import SwiftUI
import MailCore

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
            MailCommands(model: model)
        }

        WindowGroup("New Message", id: ComposeWindow.id, for: ComposeDraft.self) { $draft in
            ComposeView(draft: draft ?? ComposeDraft())
                .environment(model)
        }
        .defaultSize(width: 680, height: 560)
    }
}

enum ComposeWindow {
    static let id = "compose"

    /// Prepares the draft (a reply needs the original's body), then opens its window.
    @MainActor
    static func open(_ kind: OutgoingMessage.Kind, model: AppModel, openWindow: OpenWindowAction) {
        Task {
            let draft = await model.draft(kind)
            openWindow(id: id, value: draft)
        }
    }
}

struct MailCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Message") { ComposeWindow.open(.new, model: model, openWindow: openWindow) }
                .keyboardShortcut("n", modifiers: [.command])
            Button("Sync All Accounts") { model.syncAll() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Message") {
            Group {
                Button("Reply") { ComposeWindow.open(.reply, model: model, openWindow: openWindow) }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("Reply All") { ComposeWindow.open(.replyAll, model: model, openWindow: openWindow) }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Forward") { ComposeWindow.open(.forward, model: model, openWindow: openWindow) }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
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
            .disabled(model.selectedMessage == nil)
        }
        #if DEBUG
        CommandMenu("Debug") {
            Button("Load Sample Data") { model.loadSampleData() }
        }
        #endif
    }
}
