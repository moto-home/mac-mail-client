import Foundation

/// OAuth 2.0 authorization code flow with PKCE for a public (desktop) client. No client secret.
public struct OAuthProvider: Sendable, Hashable {
    public var authorizeURL: URL
    public var tokenURL: URL
    public var clientId: String
    public var redirectURI: String
    public var scopes: [String]
    public var extraAuthorizeParameters: [String: String]

    /// The URL scheme ASWebAuthenticationSession waits for.
    public var callbackScheme: String { URLComponents(string: redirectURI)?.scheme ?? "" }

    public init(authorizeURL: URL, tokenURL: URL, clientId: String, redirectURI: String, scopes: [String],
                extraAuthorizeParameters: [String: String] = [:]) {
        self.authorizeURL = authorizeURL
        self.tokenURL = tokenURL
        self.clientId = clientId
        self.redirectURI = redirectURI
        self.scopes = scopes
        self.extraAuthorizeParameters = extraAuthorizeParameters
    }

    /// Google, installed-app client of type iOS/macOS. Redirect uses the reversed client id scheme.
    public static func google(clientId: String) -> OAuthProvider {
        let scheme = clientId.split(separator: ".").reversed().joined(separator: ".")
        return OAuthProvider(
            authorizeURL: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
            tokenURL: URL(string: "https://oauth2.googleapis.com/token")!,
            clientId: clientId,
            redirectURI: "\(scheme):/oauth2redirect",
            scopes: ["openid", "email", "https://www.googleapis.com/auth/gmail.modify"],
            extraAuthorizeParameters: ["access_type": "offline", "prompt": "consent"]
        )
    }

    /// Microsoft identity platform v2. `tenant` is "common" for multi-tenant apps, or a tenant domain/id
    /// for an app registered as single-tenant (Entra refuses "common" for those: AADSTS50194).
    public static func microsoft(clientId: String, bundleId: String, tenant: String = "common") -> OAuthProvider {
        OAuthProvider(
            authorizeURL: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/authorize")!,
            tokenURL: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token")!,
            clientId: clientId,
            redirectURI: "msauth.\(bundleId)://auth",
            scopes: ["openid", "email", "offline_access", "User.Read", "Mail.ReadWrite", "Mail.Send"],
            extraAuthorizeParameters: ["prompt": "select_account"]
        )
    }

    public func authorizationURL(state: String, pkce: PKCE) -> URL {
        var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        items += extraAuthorizeParameters.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        components.queryItems = items
        return components.url!
    }

    /// Reads the authorization code from the redirect, checking `state` against CSRF.
    public func authorizationCode(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") {
            // Error text arrives form-encoded, with "+" for spaces.
            let text = [error, value("error_description")].compactMap { $0 }.joined(separator: ": ")
            throw OAuthError.authorizationDenied(text.replacingOccurrences(of: "+", with: " "))
        }
        guard value("state") == expectedState else { throw OAuthError.stateMismatch }
        guard let code = value("code") else { throw OAuthError.missingCode }
        return code
    }

    public func tokenRequest(code: String, pkce: PKCE) -> URLRequest {
        formRequest([
            "client_id": clientId,
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "code_verifier": pkce.verifier
        ])
    }

    public func refreshRequest(refreshToken: String) -> URLRequest {
        formRequest([
            "client_id": clientId,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "scope": scopes.joined(separator: " ")
        ])
    }

    private func formRequest(_ fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" unescaped, which form decoding reads as a space.
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return request
    }
}

public enum OAuthError: LocalizedError, Equatable {
    case authorizationDenied(String)
    case stateMismatch
    case missingCode
    case tokenEndpoint(status: Int, body: String)
    case noRefreshToken

    public var errorDescription: String? {
        switch self {
        case .authorizationDenied(let reason): "Sign-in was refused: \(reason)"
        case .stateMismatch: "Sign-in failed: the response did not match the request. Try again."
        case .missingCode: "Sign-in failed: no authorization code came back."
        case .tokenEndpoint(let status, let body): "Sign-in failed at the token step (HTTP \(status)): \(body.prefix(500))"
        case .noRefreshToken: "This account needs to sign in again."
        }
    }
}

public struct OAuthTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date

    public init(accessToken: String, refreshToken: String?, expiresAt: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// True a minute before expiry, so a request never starts with a token about to lapse.
    public func needsRefresh(now: Date = Date()) -> Bool { expiresAt.timeIntervalSince(now) < 60 }

    struct Response: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double
    }

    /// Decodes a token endpoint response. A refresh response may omit the refresh token: keep the old one.
    public static func decode(_ data: Data, previousRefreshToken: String? = nil, now: Date = Date()) throws -> OAuthTokens {
        let response = try JSONDecoder().decode(Response.self, from: data)
        return OAuthTokens(accessToken: response.access_token,
                           refreshToken: response.refresh_token ?? previousRefreshToken,
                           expiresAt: now.addingTimeInterval(response.expires_in))
    }
}

/// Exchanges codes and refreshes tokens over HTTPS.
public struct OAuthClient: Sendable {
    public let provider: OAuthProvider
    private let session: URLSession

    public init(provider: OAuthProvider, session: URLSession = .shared) {
        self.provider = provider
        self.session = session
    }

    public func exchange(code: String, pkce: PKCE) async throws -> OAuthTokens {
        try await send(provider.tokenRequest(code: code, pkce: pkce), previousRefreshToken: nil)
    }

    public func refresh(_ tokens: OAuthTokens) async throws -> OAuthTokens {
        guard let refreshToken = tokens.refreshToken else { throw OAuthError.noRefreshToken }
        return try await send(provider.refreshRequest(refreshToken: refreshToken), previousRefreshToken: refreshToken)
    }

    private func send(_ request: URLRequest, previousRefreshToken: String?) async throws -> OAuthTokens {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw OAuthError.tokenEndpoint(status: status, body: String(decoding: data, as: UTF8.self))
        }
        return try OAuthTokens.decode(data, previousRefreshToken: previousRefreshToken)
    }
}
