import Foundation

/// The one network seam providers use, so tests can answer requests with canned data.
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct HTTPStatusError: LocalizedError, Equatable {
    public let status: Int
    public let body: String

    public var errorDescription: String? { "Server answered HTTP \(status): \(body.prefix(500))" }
}

extension URLSession: HTTPClient {
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// Adds a fresh bearer token to each request and decodes JSON responses.
public struct AuthorizedJSONClient: Sendable {
    public typealias TokenSource = @Sendable () async throws -> String

    let http: any HTTPClient
    let token: TokenSource

    public init(http: any HTTPClient, token: @escaping TokenSource) {
        self.http = http
        self.token = token
    }

    public func get<T: Decodable>(_ url: URL, as type: T.Type = T.self, headers: [String: String] = [:]) async throws -> T {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return try JSONDecoder().decode(T.self, from: try await perform(request))
    }

    /// Raw bytes, e.g. a file download.
    public func data(_ url: URL) async throws -> Data {
        try await perform(URLRequest(url: url))
    }

    /// A write (POST, PATCH, ...) with an optional JSON body. Returns the response body.
    @discardableResult
    public func send(_ method: String, _ url: URL, json: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return try await perform(request)
    }

    func perform(_ request: URLRequest) async throws -> Data {
        var request = request
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await http.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw HTTPStatusError(status: response.statusCode, body: String(decoding: data.prefix(2_000), as: UTF8.self))
        }
        return data
    }
}
