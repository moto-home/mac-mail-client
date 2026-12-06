import Foundation

/// One implementation per account type (Gmail API, Microsoft Graph, IMAP).
public protocol MailProvider: Sendable {
    func fetchFolders() async throws -> [RemoteFolder]
    /// Changes since `cursor`; nil means a first, full sync.
    func fetchChanges(since cursor: String?) async throws -> SyncBatch
}

public enum SyncStatus: Sendable, Equatable {
    case idle
    case syncing
    case failed(String)
}

/// Runs all network work off the main thread and writes results to the database.
/// The UI never waits on it: it observes the database.
public actor SyncEngine {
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
            let batch = try await provider.fetchChanges(since: cursor)
            try database.apply(batch, accountId: accountId)
            status[accountId] = .idle
        } catch {
            status[accountId] = .failed(String(describing: error))
        }
    }
}
