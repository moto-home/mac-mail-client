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

/// One round of changes from a provider, applied to the database in a single transaction.
public struct SyncBatch: Sendable {
    public var upserted: [RemoteMessage]
    public var deletedRemoteIds: [String]
    /// Cursor to store after the batch is applied. Nil keeps the previous cursor.
    public var newCursor: String?

    public init(upserted: [RemoteMessage] = [], deletedRemoteIds: [String] = [], newCursor: String? = nil) {
        self.upserted = upserted
        self.deletedRemoteIds = deletedRemoteIds
        self.newCursor = newCursor
    }
}
