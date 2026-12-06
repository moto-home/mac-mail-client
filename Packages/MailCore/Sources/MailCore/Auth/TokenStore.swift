import Foundation
import Security

public protocol TokenStore: Sendable {
    func save(_ tokens: OAuthTokens, accountId: String) throws
    func load(accountId: String) throws -> OAuthTokens?
    func delete(accountId: String) throws
}

public struct KeychainError: Error, Equatable {
    public let status: OSStatus
}

/// Stores tokens as generic passwords in the login keychain, one item per account.
public struct KeychainTokenStore: TokenStore {
    private let service: String

    public init(service: String) {
        self.service = service
    }

    private func query(_ accountId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountId
        ]
    }

    public func save(_ tokens: OAuthTokens, accountId: String) throws {
        let data = try JSONEncoder().encode(tokens)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemUpdate(query(accountId) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(accountId).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func load(accountId: String) throws -> OAuthTokens? {
        var q = query(accountId)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(OAuthTokens.self, from: data)
    }

    public func delete(accountId: String) throws {
        let status = SecItemDelete(query(accountId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Keeps tokens fresh: hands out a valid access token, refreshing and saving when needed.
public actor TokenManager {
    private let client: OAuthClient
    private let store: any TokenStore
    private let accountId: String

    public init(client: OAuthClient, store: any TokenStore, accountId: String) {
        self.client = client
        self.store = store
        self.accountId = accountId
    }

    public func accessToken() async throws -> String {
        guard var tokens = try store.load(accountId: accountId) else { throw OAuthError.noRefreshToken }
        if tokens.needsRefresh() {
            tokens = try await client.refresh(tokens)
            try store.save(tokens, accountId: accountId)
        }
        return tokens.accessToken
    }
}
