import Foundation
import os

/// One implementation per account type (Gmail API, Microsoft Graph, IMAP).
public protocol MailProvider: Sendable {
    func fetchFolders() async throws -> [RemoteFolder]
    /// Changes since `cursor` (nil: first, full sync), handed over in one or more batches.
    /// Each batch is stored before the next is fetched, so mail appears while a long sync runs.
    func fetchChanges(since cursor: String?, deliver: @Sendable (SyncBatch) async throws -> Void) async throws
    /// The full content of one message.
    func fetchBody(remoteId: String) async throws -> RemoteBody
    /// Applies an action on the server.
    func perform(_ action: MessageAction, remoteIds: [String]) async throws
    /// Sends a new message, reply or forward from this account.
    func send(_ message: OutgoingMessage) async throws
    /// The bytes of one attached file.
    func fetchAttachment(remoteId: String, attachmentId: String) async throws -> Data
}

extension MailProvider {
    /// All changes as one batch. Convenient for tests and small syncs.
    public func fetchChanges(since cursor: String?) async throws -> SyncBatch {
        let collector = BatchCollector()
        try await fetchChanges(since: cursor) { await collector.add($0) }
        return await collector.batch
    }
}

actor BatchCollector {
    private(set) var batch = SyncBatch()
    func add(_ next: SyncBatch) { batch.merge(next) }
}

public enum BodyError: LocalizedError, Equatable {
    case messageNotFound
    case noProvider

    public var errorDescription: String? {
        switch self {
        case .messageNotFound: "The message no longer exists."
        case .noProvider: "This account isn't connected to its server."
        }
    }
}

public enum SyncStatus: Sendable, Equatable {
    case idle
    case syncing
    case failed(String)
}

/// Runs all network work off the main thread and writes results to the database.
/// The UI never waits on it: it observes the database.
public actor SyncEngine {
    static let log = Logger(subsystem: "MailCore", category: "sync")
    private let database: AppDatabase
    private var providers: [String: any MailProvider] = [:]
    private var running: Set<String> = []
    public private(set) var status: [String: SyncStatus] = [:]

    public init(database: AppDatabase) {
        self.database = database
    }

    public func register(_ provider: any MailProvider, accountId: String) {
        providers[accountId] = provider
    }

    public func unregister(accountId: String) {
        providers[accountId] = nil
        status[accountId] = nil
    }

    public func syncAll() async {
        await withTaskGroup(of: Void.self) { group in
            for accountId in providers.keys {
                group.addTask { await self.sync(accountId: accountId) }
            }
        }
    }

    /// Syncs one account. A call while that account is already syncing returns at once.
    public func sync(accountId: String) async {
        guard let provider = providers[accountId], !running.contains(accountId) else { return }
        running.insert(accountId)
        status[accountId] = .syncing
        defer { running.remove(accountId) }
        do {
            let folders = try await provider.fetchFolders()
            try database.replaceFolders(folders, accountId: accountId)
            let cursor = try database.account(id: accountId)?.syncCursor
            let database = self.database
            try await provider.fetchChanges(since: cursor) { batch in
                try database.apply(batch, accountId: accountId)
            }
            status[accountId] = .idle
        } catch {
            Self.log.error("Sync failed for account \(accountId, privacy: .public): \(String(describing: error), privacy: .public)")
            status[accountId] = .failed(String(describing: error))
        }
    }

    /// The message's content: from the database when stored, otherwise downloaded once and stored.
    public func body(messageId: String) async throws -> MessageBody {
        if let stored = try database.body(messageId: messageId) { return stored }
        guard let message = try database.message(id: messageId) else { throw BodyError.messageNotFound }
        guard let provider = providers[message.accountId] else { throw BodyError.noProvider }
        let remote = try await provider.fetchBody(remoteId: message.remoteId)
        let body = MessageBody(messageId: messageId, html: remote.html, text: remote.text, to: remote.to, cc: remote.cc,
                               internetMessageId: remote.internetMessageId, referencesHeader: remote.referencesHeader,
                               attachments: remote.attachments)
        try database.save(body)
        return body
    }

    /// Applies the action to the database at once (the UI updates), then on each account's server.
    /// Moves (archive, trash) only take the message out of its folders here; the next sync shows where it went.
    /// On failure the caller should sync the accounts again, which restores the server's state.
    public func perform(_ action: MessageAction, messageIds: [String]) async throws {
        let messages = try database.applyLocally(action, messageIds: messageIds)
        for (accountId, group) in Dictionary(grouping: messages, by: \.accountId) {
            guard let provider = providers[accountId] else { continue }
            try await provider.perform(action, remoteIds: group.map(\.remoteId))
        }
    }

    public func send(_ message: OutgoingMessage, accountId: String) async throws {
        guard let provider = providers[accountId] else { throw BodyError.noProvider }
        try await provider.send(message)
    }

    /// Downloads an attached file. Files are not kept in the database; the app caches what it opens.
    public func attachment(_ attachment: Attachment, messageId: String) async throws -> Data {
        guard let message = try database.message(id: messageId) else { throw BodyError.messageNotFound }
        guard let provider = providers[message.accountId] else { throw BodyError.noProvider }
        return try await provider.fetchAttachment(remoteId: message.remoteId, attachmentId: attachment.id)
    }
}
