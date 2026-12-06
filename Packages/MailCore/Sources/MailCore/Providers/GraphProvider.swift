import Foundation

/// Microsoft Graph adapter. Syncs the well-known folders with one delta query each;
/// the cursor is a JSON map of folder id to its saved `@odata.deltaLink`.
public struct GraphProvider: MailProvider {
    public struct Options: Sendable {
        /// First sync only takes messages received in this window.
        public var initialDays = 90
        public var pageSize = 100
        public init() {}
    }

    let client: AuthorizedJSONClient
    let options: Options
    let now: @Sendable () -> Date
    static let base = URL(string: "https://graph.microsoft.com/v1.0/me/")!
    static let select = "subject,from,receivedDateTime,bodyPreview,isRead,flag,hasAttachments,conversationId,parentFolderId"

    /// Graph well-known folder names and the role each one plays here.
    static let wellKnown: [(name: String, role: FolderRole)] = [
        ("inbox", .inbox), ("sentitems", .sent), ("drafts", .drafts),
        ("archive", .archive), ("deleteditems", .trash), ("junkemail", .spam)
    ]

    public init(client: AuthorizedJSONClient, options: Options = Options(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.options = options
        self.now = now
    }

    // MARK: Folders

    public func fetchFolders() async throws -> [RemoteFolder] {
        var folders: [RemoteFolder] = []
        for (name, role) in Self.wellKnown {
            do {
                let folder: GraphFolder = try await client.get(Self.base.appendingPathComponent("mailFolders/\(name)"))
                folders.append(RemoteFolder(remoteId: folder.id, name: folder.displayName, role: role))
            } catch let error as HTTPStatusError where error.status == 404 {
                continue // e.g. no Archive folder on some mailboxes
            }
        }
        return folders
    }

    // MARK: Changes

    public func fetchChanges(since cursor: String?, deliver: @Sendable (SyncBatch) async throws -> Void) async throws {
        let folders = try await fetchFolders()
        var links = cursor.flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]

        for folder in folders {
            var url = links[folder.remoteId].flatMap(URL.init(string:)) ?? initialDeltaURL(folderId: folder.remoteId)
            while true {
                let page: DeltaPage
                do {
                    page = try await client.get(url, headers: ["Prefer": "odata.maxpagesize=\(options.pageSize)"])
                } catch let error as HTTPStatusError where error.status == 410 && links[folder.remoteId] != nil {
                    // Delta token expired: start this folder over.
                    links[folder.remoteId] = nil
                    url = initialDeltaURL(folderId: folder.remoteId)
                    continue
                }
                var batch = SyncBatch()
                for item in page.value {
                    if item.removed != nil {
                        // Removed from this folder: deleted, or moved to another folder (which reports it there).
                        batch.unlinked.append(.init(messageRemoteId: item.id, folderRemoteId: folder.remoteId))
                    } else if let message = try await complete(item, folderId: folder.remoteId) {
                        batch.upserted.append(message)
                    }
                }
                if let next = page.nextLink.flatMap(URL.init(string:)) {
                    try await deliver(batch)
                    url = next
                } else {
                    if let delta = page.deltaLink { links[folder.remoteId] = delta }
                    batch.newCursor = String(decoding: try JSONEncoder().encode(links), as: UTF8.self)
                    try await deliver(batch)
                    break
                }
            }
        }
    }

    func initialDeltaURL(folderId: String) -> URL {
        let since = now().addingTimeInterval(-Double(options.initialDays) * 86_400)
        var components = URLComponents(url: Self.base.appendingPathComponent("mailFolders/\(folderId)/messages/delta"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "$select", value: Self.select),
            URLQueryItem(name: "$filter", value: "receivedDateTime ge \(since.ISO8601Format())")
        ]
        return components.url!
    }

    /// Delta updates can carry only changed properties; fetch the whole message when the date is missing.
    func complete(_ item: GraphMessage, folderId: String) async throws -> RemoteMessage? {
        if item.receivedDateTime != nil { return item.remote(defaultFolderId: folderId) }
        var components = URLComponents(url: Self.base.appendingPathComponent("messages/\(item.id)"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "$select", value: Self.select)]
        do {
            let full: GraphMessage = try await client.get(components.url!)
            return full.remote(defaultFolderId: folderId)
        } catch let error as HTTPStatusError where error.status == 404 {
            return nil
        }
    }
}

// MARK: - Body

extension GraphProvider {
    public func fetchBody(remoteId: String) async throws -> RemoteBody {
        var components = URLComponents(url: Self.base.appendingPathComponent("messages/\(remoteId)"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "$select", value: "body,toRecipients,ccRecipients,internetMessageId")]
        let message: GraphBodyMessage = try await client.get(components.url!, headers: ["Prefer": "outlook.body-content-type=\"html\""])
        var result = RemoteBody(to: (message.toRecipients ?? []).compactMap(\.emailAddress?.address),
                                cc: (message.ccRecipients ?? []).compactMap(\.emailAddress?.address),
                                internetMessageId: message.internetMessageId)
        let list = try await attachmentList(remoteId: remoteId)
        result.attachments = list.filter { $0.isInline != true }.map {
            Attachment(id: $0.id, filename: $0.name ?? "Attachment", mimeType: $0.contentType ?? "application/octet-stream",
                       size: $0.size ?? 0)
        }
        guard let body = message.body, let content = body.content else { return result }
        if body.contentType?.lowercased() != "html" {
            result.text = content
        } else if InlineImages.references(in: content) {
            result.html = InlineImages.embed(try await inlineImages(list, remoteId: remoteId), in: content)
        } else {
            result.html = content
        }
        return result
    }

    /// Names and sizes only; bytes are fetched per file.
    func attachmentList(remoteId: String) async throws -> [GraphAttachmentList.Item] {
        let url = Self.base.appendingPathComponent("messages/\(remoteId)/attachments")
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "$select", value: "id,name,isInline,contentType,size")]
        let list: GraphAttachmentList = try await client.get(components.url!)
        return list.value
    }

    public func fetchAttachment(remoteId: String, attachmentId: String) async throws -> Data {
        try await client.data(Self.base.appendingPathComponent("messages/\(remoteId)/attachments/\(attachmentId)/$value"))
    }

    /// Inline pictures, each fetched with its bytes and Content-ID.
    func inlineImages(_ list: [GraphAttachmentList.Item], remoteId: String) async throws -> [InlineImages.Image] {
        let messageURL = Self.base.appendingPathComponent("messages/\(remoteId)")
        var images: [InlineImages.Image] = []
        for item in list where item.isInline == true && (item.size ?? 0) <= InlineImages.maxBytes {
            let file: GraphAttachment = try await client.get(messageURL.appendingPathComponent("attachments/\(item.id)"))
            guard let contentId = file.contentId, let bytes = file.contentBytes.flatMap({ Data(base64Encoded: $0) }) else { continue }
            images.append(InlineImages.Image(contentId: contentId, mimeType: file.contentType ?? "application/octet-stream", data: bytes))
        }
        return images
    }
}

struct GraphAttachmentList: Decodable {
    struct Item: Decodable { let id: String; let name: String?; let isInline: Bool?; let contentType: String?; let size: Int? }
    let value: [Item]
}

struct GraphAttachment: Decodable {
    let contentId: String?
    let contentType: String?
    let contentBytes: String?
}

// MARK: - Actions

extension GraphProvider {
    public func perform(_ action: MessageAction, remoteIds: [String]) async throws {
        for id in remoteIds {
            let url = Self.base.appendingPathComponent("messages/\(id)")
            switch action {
            case .setRead(let read):
                try await client.send("PATCH", url, json: ["isRead": read])
            case .setFlagged(let flagged):
                try await client.send("PATCH", url, json: ["flag": ["flagStatus": flagged ? "flagged" : "notFlagged"]])
            case .archive:
                try await client.send("POST", url.appendingPathComponent("move"), json: ["destinationId": "archive"])
            case .trash:
                try await client.send("POST", url.appendingPathComponent("move"), json: ["destinationId": "deleteditems"])
            }
        }
    }
}

struct GraphBodyMessage: Decodable {
    struct Body: Decodable { let contentType: String?; let content: String? }
    let body: Body?
    let toRecipients: [GraphMessage.Recipient]?
    let ccRecipients: [GraphMessage.Recipient]?
    let internetMessageId: String?
}

// MARK: - Send

extension GraphProvider {
    /// New messages go through sendMail; replies and forwards through the original message,
    /// so Exchange threads them and adds the quoted original itself.
    public func send(_ message: OutgoingMessage) async throws {
        func recipients(_ addresses: [String]) -> [[String: Any]] {
            addresses.map { ["emailAddress": ["address": $0]] }
        }
        var fields: [String: Any] = [
            "toRecipients": recipients(message.to),
            "ccRecipients": recipients(message.cc),
            "bccRecipients": recipients(message.bcc)
        ]
        if message.kind == .new || message.originalRemoteId == nil {
            fields["subject"] = message.subject
            fields["body"] = ["contentType": "Text", "content": message.text]
            try await client.send("POST", Self.base.appendingPathComponent("sendMail"),
                                  json: ["message": fields, "saveToSentItems": true])
            return
        }
        fields["subject"] = message.subject
        let action = message.kind == .forward ? "forward" : "reply"
        let url = Self.base.appendingPathComponent("messages/\(message.originalRemoteId!)/\(action)")
        try await client.send("POST", url, json: ["message": fields, "comment": message.text])
    }
}

// MARK: - Graph JSON

struct GraphFolder: Decodable {
    let id: String
    let displayName: String
}

struct DeltaPage: Decodable {
    let value: [GraphMessage]
    let nextLink: String?
    let deltaLink: String?

    enum CodingKeys: String, CodingKey {
        case value
        case nextLink = "@odata.nextLink"
        case deltaLink = "@odata.deltaLink"
    }
}

struct GraphMessage: Decodable {
    struct Address: Decodable { let name: String?; let address: String? }
    struct Recipient: Decodable { let emailAddress: Address? }
    struct Flag: Decodable { let flagStatus: String? }
    struct Removed: Decodable { let reason: String? }

    let id: String
    let subject: String?
    let bodyPreview: String?
    let receivedDateTime: String?
    let isRead: Bool?
    let hasAttachments: Bool?
    let conversationId: String?
    let parentFolderId: String?
    let from: Recipient?
    let flag: Flag?
    let removed: Removed?

    enum CodingKeys: String, CodingKey {
        case id, subject, bodyPreview, receivedDateTime, isRead, hasAttachments, conversationId, parentFolderId, from, flag
        case removed = "@removed"
    }

    func remote(defaultFolderId: String) -> RemoteMessage {
        let address = from?.emailAddress?.address ?? ""
        let name = from?.emailAddress?.name.flatMap { $0.isEmpty ? nil : $0 } ?? address
        return RemoteMessage(
            remoteId: id,
            threadId: conversationId,
            folderRemoteIds: [parentFolderId ?? defaultFolderId],
            subject: subject ?? "",
            fromName: name,
            fromAddress: address,
            date: receivedDateTime.flatMap { try? Date($0, strategy: .iso8601) } ?? Date(timeIntervalSince1970: 0),
            snippet: bodyPreview ?? "",
            isRead: isRead ?? false,
            isFlagged: flag?.flagStatus == "flagged",
            hasAttachments: hasAttachments ?? false
        )
    }
}
