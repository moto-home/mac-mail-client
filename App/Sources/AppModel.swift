import Foundation
import MailCore
import Observation

enum Mailbox: String, CaseIterable, Identifiable {
    case inbox, flagged, drafts, sent, archive, trash

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var systemImage: String {
        switch self {
        case .inbox: "tray"
        case .flagged: "flag"
        case .drafts: "doc"
        case .sent: "paperplane"
        case .archive: "archivebox"
        case .trash: "trash"
        }
    }

    var role: FolderRole? {
        switch self {
        case .inbox: .inbox
        case .flagged: nil
        case .drafts: .drafts
        case .sent: .sent
        case .archive: .archive
        case .trash: .trash
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var mailbox: Mailbox = .inbox { didSet { restartMessageStream() } }
    /// nil = all accounts (unified).
    var accountId: String? { didSet { restartMessageStream(); restartSummaryStream() } }
    var searchText = "" { didSet { restartMessageStream() } }
    var selectedMessageId: Message.ID?

    private(set) var messages: [Message] = []
    private(set) var summary = MailboxSummary()
    var errorMessage: String?
    var isSyncing = false
    var syncError: String?

    let database: AppDatabase
    let syncEngine: SyncEngine
    let tokenStore: any TokenStore
    private var messageTask: Task<Void, Never>?
    private var summaryTask: Task<Void, Never>?
    var autoSyncTask: Task<Void, Never>?

    init() {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            database = try AppDatabase.onDisk(directory: support.appendingPathComponent(AppConfig.bundleId))
        } catch {
            // The app is unusable without its store; fail loudly during development.
            fatalError("Could not open the mail database: \(error)")
        }
        syncEngine = SyncEngine(database: database)
        tokenStore = KeychainTokenStore(service: AppConfig.bundleId + ".oauth")
        restartMessageStream()
        restartSummaryStream()
        startSyncing()
    }

    var selectedMessage: Message? {
        messages.first { $0.id == selectedMessageId }
    }

    var listTitle: String { mailbox.title }

    var listSubtitle: String {
        let scope = accountId.flatMap { id in summary.accounts.first { $0.id == id }?.email } ?? "All accounts"
        let unread = messages.filter { !$0.isRead }.count
        let counts = "\(scope) · \(messages.count) messages" + (unread > 0 ? ", \(unread) unread" : "")
        return syncError == nil ? counts : counts + " · Sync failed"
    }

    func account(for message: Message) -> Account? {
        summary.accounts.first { $0.id == message.accountId }
    }

    func syncAll() {
        Task { await runSync() }
    }

    func removeAccount(_ account: Account) {
        do {
            try tokenStore.delete(accountId: account.id)
            try database.deleteAccount(id: account.id)
            Task { await syncEngine.unregister(accountId: account.id) }
            if accountId == account.id { accountId = nil }
        } catch {
            errorMessage = "Could not remove \(account.email): \(error.localizedDescription)"
        }
    }

    private func restartMessageStream() {
        messageTask?.cancel()
        let query = MessageQuery(accountId: accountId, role: mailbox.role, flaggedOnly: mailbox == .flagged,
                                 search: searchText)
        let stream = database.messageStream(query)
        messageTask = Task { [weak self] in
            do {
                for try await messages in stream {
                    self?.messages = messages
                }
            } catch is CancellationError {
            } catch {
                self?.errorMessage = "Could not read messages: \(error.localizedDescription)"
            }
        }
    }

    private func restartSummaryStream() {
        summaryTask?.cancel()
        let stream = database.summaryStream(accountId: accountId)
        summaryTask = Task { [weak self] in
            do {
                for try await summary in stream {
                    self?.summary = summary
                }
            } catch is CancellationError {
            } catch {
                self?.errorMessage = "Could not read accounts: \(error.localizedDescription)"
            }
        }
    }
}
