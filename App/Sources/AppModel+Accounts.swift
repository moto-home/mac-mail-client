import Foundation
import MailCore

enum SignInError: LocalizedError {
    case missingClientId(AccountKind)

    var errorDescription: String? {
        switch self {
        case .missingClientId(let kind):
            "No OAuth client id for \(kind.displayName). Add it to Config/Local.xcconfig and rebuild."
        }
    }
}

extension AppModel {
    func oauthProvider(for kind: AccountKind) throws -> OAuthProvider {
        switch kind {
        case .gmail:
            guard let id = AppConfig.googleClientId else { throw SignInError.missingClientId(kind) }
            return .google(clientId: id)
        case .microsoft365:
            guard let id = AppConfig.microsoftClientId else { throw SignInError.missingClientId(kind) }
            return .microsoft(clientId: id, bundleId: AppConfig.bundleId, tenant: AppConfig.microsoftTenant)
        case .imap:
            preconditionFailure("IMAP accounts sign in with a password")
        }
    }

    /// Finishes OAuth after the browser returns: exchanges the code, reads the profile, stores tokens and account.
    func completeSignIn(kind: AccountKind, provider: OAuthProvider, callback: URL, state: String, pkce: PKCE) async throws {
        let code = try provider.authorizationCode(from: callback, expectedState: state)
        let tokens = try await OAuthClient(provider: provider).exchange(code: code, pkce: pkce)
        let profile = try await ProfileFetcher.fetch(kind: kind, accessToken: tokens.accessToken)
        let existing = summary.accounts.first { $0.kind == kind && $0.email.caseInsensitiveCompare(profile.email) == .orderedSame }
        let account = Account(id: existing?.id ?? UUID().uuidString, kind: kind, email: profile.email,
                              displayName: profile.displayName, syncCursor: existing?.syncCursor)
        try tokenStore.save(tokens, accountId: account.id)
        try database.save(account)
        await register(account)
        await runSync(accountId: account.id)
    }
}

// MARK: - Sync

extension AppModel {
    /// Builds the sync adapter for an account. Accounts without one yet (IMAP, sample data) return nil.
    func makeProvider(for account: Account) -> (any MailProvider)? {
        guard !account.id.hasPrefix("sample-") else { return nil }
        switch account.kind {
        case .gmail:
            guard let oauth = try? oauthProvider(for: .gmail) else { return nil }
            let tokens = TokenManager(client: OAuthClient(provider: oauth), store: tokenStore, accountId: account.id)
            return GmailProvider(client: AuthorizedJSONClient(http: URLSession.shared, token: { try await tokens.accessToken() }))
        case .microsoft365:
            guard let oauth = try? oauthProvider(for: .microsoft365) else { return nil }
            let tokens = TokenManager(client: OAuthClient(provider: oauth), store: tokenStore, accountId: account.id)
            return GraphProvider(client: AuthorizedJSONClient(http: URLSession.shared, token: { try await tokens.accessToken() }))
        case .imap:
            return nil
        }
    }

    func register(_ account: Account) async {
        if let provider = makeProvider(for: account) {
            await syncEngine.register(provider, accountId: account.id)
        }
    }

    /// Registers every stored account, syncs once, then keeps syncing every minute while the app runs.
    func startSyncing() {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            guard let self else { return }
            for account in (try? database.accounts()) ?? [] {
                await register(account)
            }
            while !Task.isCancelled {
                await runSync()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func runSync(accountId: String? = nil) async {
        isSyncing = true
        if let accountId {
            await syncEngine.sync(accountId: accountId)
        } else {
            await syncEngine.syncAll()
        }
        let statuses = await syncEngine.status
        let failures = statuses.compactMap { id, status -> String? in
            guard case .failed(let reason) = status else { return nil }
            let email = summary.accounts.first { $0.id == id }?.email ?? id
            return "\(email): \(reason)"
        }
        syncError = failures.isEmpty ? nil : failures.sorted().joined(separator: "\n")
        isSyncing = false
    }
}
