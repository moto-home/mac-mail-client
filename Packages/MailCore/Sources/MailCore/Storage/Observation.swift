import Foundation
import GRDB

/// What the sidebar shows: accounts and unread counts per mailbox.
public struct MailboxSummary: Sendable, Equatable {
    public var accounts: [Account]
    public var unread: [FolderRole: Int]

    public init(accounts: [Account] = [], unread: [FolderRole: Int] = [:]) {
        self.accounts = accounts
        self.unread = unread
    }
}

extension AppDatabase {
    /// Emits the current messages for `query`, then again after every change that affects them.
    public func messageStream(_ query: MessageQuery) -> AsyncThrowingStream<[Message], any Error> {
        stream(ValueObservation.tracking { db in try Self.fetchMessages(db, query) })
    }

    public func summaryStream(accountId: String?) -> AsyncThrowingStream<MailboxSummary, any Error> {
        stream(ValueObservation.tracking { db in
            let accounts = try Account.order(Column("email")).fetchAll(db)
            var unread: [FolderRole: Int] = [:]
            for role in [FolderRole.inbox, .drafts, .spam] {
                unread[role] = try Self.fetchUnreadCount(db, role: role, accountId: accountId)
            }
            return MailboxSummary(accounts: accounts, unread: unread)
        })
    }

    private func stream<Value: Sendable>(_ observation: ValueObservation<ValueReducers.Fetch<Value>>)
        -> AsyncThrowingStream<Value, any Error> {
        let writer = self.writer
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await value in observation.values(in: writer) {
                        continuation.yield(value)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
