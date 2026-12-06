import Foundation

public struct RemoteFolder: Sendable, Hashable {
    public var remoteId: String
    public var name: String
    public var role: FolderRole

    public init(remoteId: String, name: String, role: FolderRole) {
        self.remoteId = remoteId
        self.name = name
        self.role = role
    }
}

public struct RemoteMessage: Sendable, Hashable {
    public var remoteId: String
    public var threadId: String?
    public var folderRemoteIds: [String]
    public var subject: String
    public var fromName: String
    public var fromAddress: String
    public var date: Date
    public var snippet: String
    public var isRead: Bool
    public var isFlagged: Bool
    public var hasAttachments: Bool

    public init(remoteId: String, threadId: String? = nil, folderRemoteIds: [String], subject: String, fromName: String,
                fromAddress: String, date: Date, snippet: String, isRead: Bool = false, isFlagged: Bool = false,
                hasAttachments: Bool = false) {
        self.remoteId = remoteId
        self.threadId = threadId
        self.folderRemoteIds = folderRemoteIds
        self.subject = subject
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.date = date
        self.snippet = snippet
        self.isRead = isRead
        self.isFlagged = isFlagged
        self.hasAttachments = hasAttachments
    }
}

/// Something the user does to messages. Applied locally at once, then on the server.
public enum MessageAction: Sendable, Hashable {
    case setRead(Bool)
    case setFlagged(Bool)
    /// Out of the inbox (Gmail: remove the INBOX label; Microsoft 365: move to Archive).
    case archive
    /// To the provider's trash folder.
    case trash
}

/// A message's content as the provider returns it. Either part can be missing.
public struct RemoteBody: Sendable, Hashable {
    public var html: String?
    public var text: String?
    public var to: [String]
    public var cc: [String]
    public var internetMessageId: String?
    public var referencesHeader: String?
    public var attachments: [Attachment]

    public init(html: String? = nil, text: String? = nil, to: [String] = [], cc: [String] = [],
                internetMessageId: String? = nil, referencesHeader: String? = nil, attachments: [Attachment] = []) {
        self.html = html
        self.text = text
        self.to = to
        self.cc = cc
        self.internetMessageId = internetMessageId
        self.referencesHeader = referencesHeader
        self.attachments = attachments
    }
}

/// One round of changes from a provider, applied to the database in a single transaction.
public struct SyncBatch: Sendable {
    public var upserted: [RemoteMessage]
    public var deletedRemoteIds: [String]
    /// Message removed from one folder (remote message id, remote folder id). It is deleted once no folder holds it.
    public var unlinked: [Unlink]
    /// Cursor to store after the batch is applied. Nil keeps the previous cursor.
    public var newCursor: String?

    public init(upserted: [RemoteMessage] = [], deletedRemoteIds: [String] = [], unlinked: [Unlink] = [], newCursor: String? = nil) {
        self.upserted = upserted
        self.deletedRemoteIds = deletedRemoteIds
        self.unlinked = unlinked
        self.newCursor = newCursor
    }

    public struct Unlink: Sendable, Hashable {
        public var messageRemoteId: String
        public var folderRemoteId: String

        public init(messageRemoteId: String, folderRemoteId: String) {
            self.messageRemoteId = messageRemoteId
            self.folderRemoteId = folderRemoteId
        }
    }

    /// Folds a later batch into this one, as if both had been applied in order.
    mutating func merge(_ later: SyncBatch) {
        let laterUpserts = Set(later.upserted.map(\.remoteId))
        let laterDeletes = Set(later.deletedRemoteIds)
        upserted = upserted.filter { !laterUpserts.contains($0.remoteId) && !laterDeletes.contains($0.remoteId) } + later.upserted
        deletedRemoteIds = deletedRemoteIds.filter { !laterUpserts.contains($0) && !laterDeletes.contains($0) } + later.deletedRemoteIds
        unlinked += later.unlinked
        newCursor = later.newCursor ?? newCursor
    }
}
