import SwiftUI
import MailCore

struct MessageListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(model.messages, selection: $model.selectedMessageId) { message in
            MessageRow(message: message, tint: model.account(for: message)?.kind.tint ?? .gray)
                .tag(message.id)
        }
        .listStyle(.inset)
        .onDeleteCommand { model.perform(.trash, on: model.selectedIds) }
        .overlay {
            if model.messages.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: model.mailbox.systemImage, description: Text(emptyHint))
            }
        }
        .navigationTitle(model.listTitle)
        .navigationSubtitle(model.listSubtitle)
        .toolbar {
            ToolbarItemGroup {
                MessageActionButtons()
            }
            ToolbarItem {
                if model.isSyncing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Sync", systemImage: model.syncError == nil ? "arrow.clockwise" : "exclamationmark.triangle") {
                        model.syncAll()
                    }
                    .help(model.syncError ?? "Sync all accounts")
                }
            }
        }
    }

    private var emptyTitle: String {
        model.searchText.isEmpty ? "No Messages" : "No Results"
    }

    private var emptyHint: String {
        if !model.searchText.isEmpty { return "Nothing matches “\(model.searchText)”." }
        return model.summary.accounts.isEmpty ? "Add an account from the sidebar to get started." : "This mailbox is empty."
    }
}

/// Archive, Trash, Flag and Read for the selected message.
struct MessageActionButtons: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let isFlagged = model.selectedMessage?.isFlagged == true
        let isUnread = model.selectedMessage?.isRead == false
        Button("New Message", systemImage: "square.and.pencil") {
            ComposeWindow.open(.new, model: model, openWindow: openWindow)
        }
        .help("New Message (⌘N)")
        Group {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                ComposeWindow.open(.reply, model: model, openWindow: openWindow)
            }
            .help("Reply (⌘R)")
            Button("Reply All", systemImage: "arrowshape.turn.up.left.2") {
                ComposeWindow.open(.replyAll, model: model, openWindow: openWindow)
            }
            .help("Reply All (⇧⌘R)")
            Button("Forward", systemImage: "arrowshape.turn.up.right") {
                ComposeWindow.open(.forward, model: model, openWindow: openWindow)
            }
            .help("Forward (⇧⌘F)")
            Button("Archive", systemImage: "archivebox") { model.perform(.archive, on: model.selectedIds) }
                .help("Archive (⌃⌘A)")
            Button("Trash", systemImage: "trash") { model.perform(.trash, on: model.selectedIds) }
                .help("Move to Trash (⌫)")
            Button(isFlagged ? "Unflag" : "Flag", systemImage: isFlagged ? "flag.slash" : "flag") { model.toggleFlag() }
                .help("Flag (⇧⌘L)")
            Button(isUnread ? "Mark as Read" : "Mark as Unread",
                   systemImage: isUnread ? "envelope.open" : "envelope.badge") { model.toggleRead() }
                .help("Mark as Read or Unread (⇧⌘U)")
        }
        .disabled(model.selectedMessage == nil)
    }
}

struct MessageRow: View {
    let message: Message
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(message.isRead ? .clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .accessibilityLabel(message.isRead ? "" : "Unread")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(message.fromName).fontWeight(message.isRead ? .regular : .semibold).lineLimit(1)
                    Spacer()
                    Text(message.date, format: .relative(presentation: .named))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Circle().fill(tint).frame(width: 7, height: 7)
                    Text(message.subject).fontWeight(message.isRead ? .regular : .semibold).lineLimit(1)
                    Spacer(minLength: 0)
                    if message.isFlagged { Image(systemName: "flag.fill").foregroundStyle(.orange).accessibilityLabel("Flagged") }
                    if message.hasAttachments { Image(systemName: "paperclip").accessibilityLabel("Attachment") }
                }
                Text(message.snippet).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}
