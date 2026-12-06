import Foundation

/// Gmail API adapter. First sync lists recent messages; later syncs read `history.list` from the stored historyId.
public struct GmailProvider: MailProvider {
    public struct Options: Sendable {
        /// Gmail search used for the first sync window.
        public var initialQuery = "newer_than:90d"
        public var initialLimit = 2_000
        public var concurrency = 8
        public init() {}
    }

    let client: AuthorizedJSONClient
    let options: Options
    static let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!

    public init(client: AuthorizedJSONClient, options: Options = Options()) {
        self.client = client
        self.options = options
    }

    // MARK: Folders

    static let systemRoles: [String: FolderRole] = [
        "INBOX": .inbox, "SENT": .sent, "DRAFT": .drafts, "TRASH": .trash, "SPAM": .spam
    ]

    public func fetchFolders() async throws -> [RemoteFolder] {
        let response: LabelList = try await client.get(Self.url("labels"))
        return response.labels.compactMap { label in
            if let role = Self.systemRoles[label.id] {
                return RemoteFolder(remoteId: label.id, name: label.name.capitalized, role: role)
            }
            return label.type == "user" ? RemoteFolder(remoteId: label.id, name: label.name, role: .custom) : nil
        }
    }

    // MARK: Changes

    public func fetchChanges(since cursor: String?, deliver: @Sendable (SyncBatch) async throws -> Void) async throws {
        guard let cursor else { return try await fullSync(deliver: deliver) }
        let batch: SyncBatch
        do {
            batch = try await incrementalSync(from: cursor)
        } catch let error as HTTPStatusError where error.status == 404 {
            // historyId too old: Gmail asks for a full sync.
            return try await fullSync(deliver: deliver)
        }
        try await deliver(batch)
    }

    /// Lists recent ids, then stores their headers 100 at a time, newest first. The cursor comes with the last batch.
    func fullSync(deliver: @Sendable (SyncBatch) async throws -> Void) async throws {
        // Read the historyId first, so changes made while listing are picked up next time.
        let profile: Profile = try await client.get(Self.url("profile"))
        var ids: [String] = []
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "maxResults", value: "500"), URLQueryItem(name: "q", value: options.initialQuery)]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let page: MessageList = try await client.get(Self.url("messages", query))
            ids += (page.messages ?? []).map(\.id)
            pageToken = page.nextPageToken
        } while pageToken != nil && ids.count < options.initialLimit
        ids = Array(ids.prefix(options.initialLimit))
        var start = 0
        repeat {
            let chunk = Array(ids[start..<min(start + 100, ids.count)])
            start += chunk.count
            let (messages, missing) = try await fetchMetadata(chunk)
            try await deliver(SyncBatch(upserted: messages, deletedRemoteIds: missing,
                                        newCursor: start >= ids.count ? profile.historyId : nil))
        } while start < ids.count
    }

    func incrementalSync(from historyId: String) async throws -> SyncBatch {
        var changed = Set<String>()
        var deleted = Set<String>()
        var latest = historyId
        var pageToken: String?
        repeat {
            var query = [URLQueryItem(name: "startHistoryId", value: historyId)]
            if let pageToken { query.append(URLQueryItem(name: "pageToken", value: pageToken)) }
            let page: HistoryList = try await client.get(Self.url("history", query))
            for record in page.history ?? [] {
                for item in (record.messagesAdded ?? []) + (record.labelsAdded ?? []) + (record.labelsRemoved ?? []) {
                    changed.insert(item.message.id)
                }
                for item in record.messagesDeleted ?? [] {
                    deleted.insert(item.message.id)
                }
            }
            latest = page.historyId ?? latest
            pageToken = page.nextPageToken
        } while pageToken != nil
        changed.subtract(deleted)
        let (messages, missing) = try await fetchMetadata(changed.sorted())
        return SyncBatch(upserted: messages, deletedRemoteIds: Array(deleted) + missing, newCursor: latest)
    }

    /// Fetches headers and labels for each id, a few at a time. Ids that answer 404 were deleted meanwhile.
    func fetchMetadata(_ ids: [String]) async throws -> (messages: [RemoteMessage], missing: [String]) {
        var messages: [RemoteMessage] = []
        var missing: [String] = []
        var index = 0
        while index < ids.count {
            let chunk = ids[index..<min(index + options.concurrency, ids.count)]
            index += chunk.count
            try await withThrowingTaskGroup(of: (String, GmailMessage?).self) { group in
                for id in chunk {
                    group.addTask {
                        do {
                            return (id, try await self.client.get(Self.messageURL(id), as: GmailMessage.self))
                        } catch let error as HTTPStatusError where error.status == 404 {
                            return (id, nil)
                        }
                    }
                }
                for try await (id, message) in group {
                    if let message { messages.append(message.remote) } else { missing.append(id) }
                }
            }
        }
        return (messages, missing)
    }

    // MARK: URLs

    static func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        return components.url!
    }

    static func messageURL(_ id: String) -> URL {
        url("messages/\(id)", [
            URLQueryItem(name: "format", value: "metadata"),
            URLQueryItem(name: "metadataHeaders", value: "From"),
            URLQueryItem(name: "metadataHeaders", value: "Subject")
        ])
    }
}

// MARK: - Gmail JSON

struct LabelList: Decodable {
    struct Label: Decodable { let id: String; let name: String; let type: String? }
    let labels: [Label]
}

struct Profile: Decodable { let historyId: String }

struct MessageList: Decodable {
    struct Ref: Decodable { let id: String }
    let messages: [Ref]?
    let nextPageToken: String?
}

struct HistoryList: Decodable {
    struct MessageRef: Decodable { let id: String }
    struct Item: Decodable { let message: MessageRef }
    struct Record: Decodable {
        let messagesAdded: [Item]?
        let messagesDeleted: [Item]?
        let labelsAdded: [Item]?
        let labelsRemoved: [Item]?
    }
    let history: [Record]?
    let historyId: String?
    let nextPageToken: String?
}

struct GmailMessage: Decodable {
    struct Header: Decodable { let name: String; let value: String }
    struct Payload: Decodable { let mimeType: String?; let headers: [Header]? }
    let id: String
    let threadId: String?
    let labelIds: [String]?
    let snippet: String?
    let internalDate: String?
    let payload: Payload?

    func header(_ name: String) -> String? {
        payload?.headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    var remote: RemoteMessage {
        let labels = labelIds ?? []
        let sender = EmailAddress.parse(header("From") ?? "")
        let millis = Double(internalDate ?? "") ?? 0
        return RemoteMessage(
            remoteId: id,
            threadId: threadId,
            folderRemoteIds: labels,
            subject: header("Subject") ?? "",
            fromName: sender.name,
            fromAddress: sender.address,
            date: Date(timeIntervalSince1970: millis / 1_000),
            snippet: Self.decodeEntities(snippet ?? ""),
            isRead: !labels.contains("UNREAD"),
            isFlagged: labels.contains("STARRED"),
            hasAttachments: payload?.mimeType == "multipart/mixed"
        )
    }

    /// Gmail snippets arrive HTML-escaped.
    static func decodeEntities(_ text: String) -> String {
        [("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

public enum EmailAddress {
    /// Splits `"Ana Pop" <ana@example.com>` into name and address. A bare address is its own name.
    public static func parse(_ raw: String) -> (name: String, address: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close else {
            return (trimmed, trimmed)
        }
        let address = String(trimmed[trimmed.index(after: open)..<close])
        var name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
        return (name.isEmpty ? address : name, address)
    }
}
