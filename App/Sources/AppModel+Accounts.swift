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
            return .microsoft(clientId: id, bundleId: AppConfig.bundleId)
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
    }
}
