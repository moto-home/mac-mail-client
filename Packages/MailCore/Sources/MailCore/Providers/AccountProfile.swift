import Foundation

/// Who signed in: read right after OAuth so the account can be named and stored.
public struct AccountProfile: Sendable, Equatable {
    public var email: String
    public var displayName: String

    public init(email: String, displayName: String) {
        self.email = email
        self.displayName = displayName
    }
}

public enum ProfileError: LocalizedError, Equatable {
    case http(status: Int)
    case missingEmail

    public var errorDescription: String? {
        switch self {
        case .http(let status): "Could not read the account profile (HTTP \(status))."
        case .missingEmail: "The account profile has no email address."
        }
    }
}

public enum ProfileFetcher {
    /// Gmail API `users/me/profile`.
    public static func gmailRequest(accessToken: String) -> URLRequest {
        bearer(URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/profile")!, accessToken)
    }

    /// Microsoft Graph `/me`.
    public static func graphRequest(accessToken: String) -> URLRequest {
        bearer(URL(string: "https://graph.microsoft.com/v1.0/me?$select=displayName,mail,userPrincipalName")!, accessToken)
    }

    public static func decodeGmail(_ data: Data) throws -> AccountProfile {
        struct Body: Decodable { let emailAddress: String }
        let body = try JSONDecoder().decode(Body.self, from: data)
        return AccountProfile(email: body.emailAddress, displayName: body.emailAddress)
    }

    public static func decodeGraph(_ data: Data) throws -> AccountProfile {
        struct Body: Decodable { let displayName: String?; let mail: String?; let userPrincipalName: String? }
        let body = try JSONDecoder().decode(Body.self, from: data)
        guard let email = body.mail ?? body.userPrincipalName else { throw ProfileError.missingEmail }
        return AccountProfile(email: email, displayName: body.displayName ?? email)
    }

    public static func fetch(kind: AccountKind, accessToken: String, session: URLSession = .shared) async throws -> AccountProfile {
        let request: URLRequest
        switch kind {
        case .gmail: request = gmailRequest(accessToken: accessToken)
        case .microsoft365: request = graphRequest(accessToken: accessToken)
        case .imap: preconditionFailure("IMAP accounts do not use OAuth profiles")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw ProfileError.http(status: status) }
        return kind == .gmail ? try decodeGmail(data) : try decodeGraph(data)
    }

    private static func bearer(_ url: URL, _ token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }
}
