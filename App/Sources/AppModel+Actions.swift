import Foundation
import MailCore

extension AppModel {
    /// The selected message, for menu commands and toolbar buttons.
    var selectedIds: [Message.ID] { selectedMessageId.map { [$0] } ?? [] }

    /// Applies an action: the list updates at once, the server follows. Moves select the next message first.
    func perform(_ action: MessageAction, on ids: [Message.ID]) {
        guard !ids.isEmpty else { return }
        let accountIds = Set(messages.filter { ids.contains($0.id) }.map(\.accountId))
        if action == .archive || action == .trash, let selected = selectedMessageId, ids.contains(selected) {
            selectedMessageId = nextMessageId(after: selected, skipping: Set(ids))
        }
        Task {
            var failed = false
            do {
                try await syncEngine.perform(action, messageIds: ids)
            } catch {
                failed = true
                errorMessage = "Couldn't update the message on the server: \(error.localizedDescription)"
            }
            // A move shows up in its new folder after a sync; a failure is undone by one.
            if failed || action == .archive || action == .trash {
                for accountId in accountIds { await runSync(accountId: accountId) }
            }
        }
    }

    func toggleRead() {
        guard let message = selectedMessage else { return }
        perform(.setRead(!message.isRead), on: [message.id])
    }

    func toggleFlag() {
        guard let message = selectedMessage else { return }
        perform(.setFlagged(!message.isFlagged), on: [message.id])
    }

    private func nextMessageId(after id: Message.ID, skipping: Set<Message.ID>) -> Message.ID? {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return nil }
        let after = messages[index...].first { !skipping.contains($0.id) }
        return (after ?? messages[..<index].last { !skipping.contains($0.id) })?.id
    }
}
