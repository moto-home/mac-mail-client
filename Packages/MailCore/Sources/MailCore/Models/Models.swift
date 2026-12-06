import Foundation
import GRDB

public enum AccountKind: String, Codable, Sendable, CaseIterable {
    case gmail
    case microsoft365
    case imap

    public var displayName: String {
        switch self {
        case .gmail: "Gmail"
        case .microsoft365: "Microsoft 365"
        case .imap: "IMAP"
        }
    }
}

public struct Account: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    public var id: String
    public var kind: AccountKind
    public var email: String
    public var displayName: String
    /// Opaque provider cursor: Gmail historyId, Graph delta links (JSON), IMAP UID state.
    public var syncCursor: String?

    public init(id: String = UUID().uuidString, kind: AccountKind, email: String, displayName: String, syncCursor: String? = nil) {
        self.id = id
        self.kind = kind
        self.email = email
        self.displayName = displayName
        self.syncCursor = syncCursor
    }
}

public enum FolderRole: String, Codable, Sendable {
    case inbox, sent, drafts, archive, trash, spam, custom
}

public struct Folder: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    /// Local id: "<accountId>/<remoteId>".
    public var id: String
    public var accountId: String
    public var remoteId: String
    public var name: String
    public var role: FolderRole

    public init(accountId: String, remoteId: String, name: String, role: FolderRole) {
        self.id = Folder.localId(accountId: accountId, remoteId: remoteId)
        self.accountId = accountId
        self.remoteId = remoteId
        self.name = name
        self.role = role
    }

    public static func localId(accountId: String, remoteId: String) -> String { "\(accountId)/\(remoteId)" }
}

public struct Message: Codable, Sendable, Hashable, Identifiable, FetchableRecord, PersistableRecord {
    /// Local id: "<accountId>/<remoteId>".
    public var id: String
    public var accountId: String
    public var remoteId: String
    public var threadId: String?
    public var subject: String
    public var fromName: String
    public var fromAddress: String
    public var date: Date
    public var snippet: String
    public var isRead: Bool
    public var isFlagged: Bool
    public var hasAttachments: Bool

    public init(accountId: String, remoteId: String, threadId: String? = nil, subject: String, fromName: String,
                fromAddress: String, date: Date, snippet: String, isRead: Bool = false, isFlagged: Bool = false,
                hasAttachments: Bool = false) {
        self.id = Message.localId(accountId: accountId, remoteId: remoteId)
        self.accountId = accountId
        self.remoteId = remoteId
        self.threadId = threadId
        self.subject = subject
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.date = date
        self.snippet = snippet
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
    }

    public static func localId(accountId: String, remoteId: String) -> String { "\(accountId)/\(remoteId)" }
}

/// Many-to-many link: a Gmail message can carry several labels.
struct MessageFolder: Codable, Sendable, FetchableRecord, PersistableRecord {
    var messageId: String
    var folderId: String
}

/// A message's content, fetched when the message is first opened and kept until the message is deleted.
public struct MessageBody: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public var messageId: String
    public var html: String?
    public var text: String?
    /// Recipient addresses, for Reply All.
    public var to: [String]
    public var cc: [String]
    /// The Message-ID and References headers, for threading replies.
    public var internetMessageId: String?
    public var referencesHeader: String?
    /// Attached files, downloaded only when opened or saved.
    public var attachments: [Attachment]

    public init(messageId: String, html: String?, text: String?, to: [String] = [], cc: [String] = [],
                internetMessageId: String? = nil, referencesHeader: String? = nil, attachments: [Attachment] = []) {
        self.messageId = messageId
        self.html = html
        self.text = text
        self.to = to
        self.cc = cc
        self.internetMessageId = internetMessageId
        self.referencesHeader = referencesHeader
        self.attachments = attachments
    }
}

public struct Attachment: Codable, Sendable, Hashable, Identifiable {
    /// The provider's id for the file within its message.
    public var id: String
    public var filename: String
    public var mimeType: String
    public var size: Int

    public init(id: String, filename: String, mimeType: String, size: Int) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
    }
}
