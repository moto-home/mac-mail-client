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

    // MARK: Actions

    public func perform(_ action: MessageAction, remoteIds: [String]) async throws {
        guard !remoteIds.isEmpty else { return }
        let (add, remove): ([String], [String])
        switch action {
        case .setRead(let read): (add, remove) = read ? ([], ["UNREAD"]) : (["UNREAD"], [])
        case .setFlagged(let flagged): (add, remove) = flagged ? (["STARRED"], []) : ([], ["STARRED"])
        case .archive: (add, remove) = ([], ["INBOX"])
        case .trash:
            for id in remoteIds { try await client.send("POST", Self.url("messages/\(id)/trash")) }
            return
        }
        for start in stride(from: 0, to: remoteIds.count, by: 1_000) {
            let ids = Array(remoteIds[start..<min(start + 1_000, remoteIds.count)])
            try await client.send("POST", Self.url("messages/batchModify"),
                                  json: ["ids": ids, "addLabelIds": add, "removeLabelIds": remove])
        }
    }

    // MARK: Send

    public func send(_ message: OutgoingMessage) async throws {
        var json: [String: Any] = ["raw": Self.base64URLEncode(Data(MIMEMessage.plainText(message).utf8))]
        if message.kind != .new, message.kind != .forward, let threadId = message.threadId { json["threadId"] = threadId }
        try await client.send("POST", Self.url("messages/send"), json: json)
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: Body

    public func fetchBody(remoteId: String) async throws -> RemoteBody {
        let message: GmailFullMessage = try await client.get(Self.url("messages/\(remoteId)", [URLQueryItem(name: "format", value: "full")]))
        var body = RemoteBody()
        guard let payload = message.payload else { return body }
        body.to = EmailAddress.list(payload.header("To") ?? "")
        body.cc = EmailAddress.list(payload.header("Cc") ?? "")
        body.internetMessageId = payload.header("Message-ID")
        body.referencesHeader = payload.header("References")
        for part in payload.textParts() {
            let isHTML = part.mimeType?.lowercased() == "text/html"
            guard isHTML ? body.html == nil : body.text == nil else { continue }
            var data = part.body?.data
            if data == nil, let attachmentId = part.body?.attachmentId {
                // Large parts are not inlined; Gmail serves them like attachments.
                let attachment: GmailFullMessage.Body = try await client.get(Self.url("messages/\(remoteId)/attachments/\(attachmentId)"))
                data = attachment.data
            }
            guard let decoded = data.flatMap(Self.base64URLDecode) else { continue }
            let text = Self.decode(decoded, charset: part.charset)
            if isHTML { body.html = text } else { body.text = text }
        }
        let html = body.html ?? ""
        body.attachments = payload.leaves().compactMap { part in
            guard let filename = part.filename, !filename.isEmpty, let id = part.body?.attachmentId else { return nil }
            // Pictures shown inside the HTML are not listed as files.
            if let contentId = part.header("Content-ID"),
               html.range(of: "cid:" + InlineImages.normalize(contentId), options: .caseInsensitive) != nil { return nil }
            return Attachment(id: id, filename: filename, mimeType: part.mimeType ?? "application/octet-stream",
                              size: part.body?.size ?? 0)
        }
        if InlineImages.references(in: html) {
            body.html = InlineImages.embed(try await inlineImages(in: payload, remoteId: remoteId), in: html)
        }
        return body
    }

    public func fetchAttachment(remoteId: String, attachmentId: String) async throws -> Data {
        let attachment: GmailFullMessage.Body = try await client.get(Self.url("messages/\(remoteId)/attachments/\(attachmentId)"))
        guard let data = attachment.data.flatMap(Self.base64URLDecode) else { throw URLError(.cannotDecodeContentData) }
        return data
    }

    /// Image parts with a Content-ID, for `cid:` references in the HTML.
    func inlineImages(in payload: GmailFullMessage.Part, remoteId: String) async throws -> [InlineImages.Image] {
        var images: [InlineImages.Image] = []
        for part in payload.leaves() {
            guard let mimeType = part.mimeType?.lowercased(), mimeType.hasPrefix("image/"),
                  let contentId = part.header("Content-ID") else { continue }
            var data = part.body?.data
            if data == nil, let attachmentId = part.body?.attachmentId {
                let attachment: GmailFullMessage.Body = try await client.get(Self.url("messages/\(remoteId)/attachments/\(attachmentId)"))
                data = attachment.data
            }
            guard let decoded = data.flatMap(Self.base64URLDecode), decoded.count <= InlineImages.maxBytes else { continue }
            images.append(InlineImages.Image(contentId: contentId, mimeType: mimeType, data: decoded))
        }
        return images
    }

    static func base64URLDecode(_ string: String) -> Data? {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }

    /// Decodes text in its declared charset, falling back to UTF-8 (with replacement characters) when unknown.
    static func decode(_ data: Data, charset: String?) -> String {
        if let charset {
            let cf = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if cf != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) {
                return text
            }
        }
        return String(decoding: data, as: UTF8.self)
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

/// `format=full` message: a MIME tree with base64url bodies.
struct GmailFullMessage: Decodable {
    struct Body: Decodable { let data: String?; let attachmentId: String?; let size: Int? }
    struct Part: Decodable {
        let mimeType: String?
        let filename: String?
        let headers: [GmailMessage.Header]?
        let body: Body?
        let parts: [Part]?

        /// text/html and text/plain parts in document order, leaving out attached files.
        func textParts() -> [Part] {
            if let parts { return parts.flatMap { $0.textParts() } }
            let type = mimeType?.lowercased()
            guard type == "text/html" || type == "text/plain", (filename ?? "").isEmpty else { return [] }
            return [self]
        }

        /// Every part without children, in document order.
        func leaves() -> [Part] {
            parts.map { $0.flatMap { $0.leaves() } } ?? [self]
        }

        func header(_ name: String) -> String? {
            headers?.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        /// The `charset` parameter of Content-Type, e.g. `windows-1250`.
        var charset: String? {
            guard let contentType = header("Content-Type") else { return nil }
            for parameter in contentType.split(separator: ";").dropFirst() {
                let pair = parameter.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, pair[0].lowercased() == "charset" {
                    return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
            }
            return nil
        }
    }
    let payload: Part?
}

public enum EmailAddress {
    /// Addresses in a header such as `Ana <ana@x.ro>, "Pop, Ion" <ion@x.ro>`. Commas inside quotes or <> don't split.
    public static func list(_ header: String) -> [String] {
        var items: [String] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        for character in header {
            switch character {
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: inAngle = true
            case ">" where !inQuotes: inAngle = false
            case "," where !inQuotes && !inAngle:
                items.append(current)
                current = ""
                continue
            default: break
            }
            current.append(character)
        }
        items.append(current)
        return items.map { parse($0).address }.filter { !$0.isEmpty }
    }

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
