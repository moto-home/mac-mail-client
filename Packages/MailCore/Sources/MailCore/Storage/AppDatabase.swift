import Foundation
import GRDB

/// Local store. Only the sync engine writes; the UI reads and observes.
public struct AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// On-disk database in Application Support, WAL mode so reads never wait for writes.
    public static func onDisk(directory: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pool = try DatabasePool(path: directory.appendingPathComponent("mail.sqlite").path)
        return try AppDatabase(pool)
    }

    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("email", .text).notNull()
                t.column("displayName", .text).notNull()
                t.column("syncCursor", .text)
            }
            try db.create(table: "folder") { t in
                t.primaryKey("id", .text)
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.column("remoteId", .text).notNull()
                t.column("name", .text).notNull()
                t.column("role", .text).notNull()
            }
            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.belongsTo("account", onDelete: .cascade).notNull()
                t.column("remoteId", .text).notNull()
                t.column("threadId", .text)
                t.column("subject", .text).notNull()
                t.column("fromName", .text).notNull()
                t.column("fromAddress", .text).notNull()
                t.column("date", .datetime).notNull().indexed()
                t.column("snippet", .text).notNull()
                t.column("isRead", .boolean).notNull()
                t.column("isFlagged", .boolean).notNull()
                t.column("hasAttachments", .boolean).notNull()
            }
            try db.create(table: "messageFolder") { t in
                t.belongsTo("message", onDelete: .cascade).notNull()
                t.belongsTo("folder", onDelete: .cascade).notNull()
                t.primaryKey(["messageId", "folderId"])
            }
            // Full-text index kept in step with `message` by triggers.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE messageSearch USING fts5(
                    messageId UNINDEXED, subject, sender, snippet,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER message_ai AFTER INSERT ON message BEGIN
                    INSERT INTO messageSearch(messageId, subject, sender, snippet)
                    VALUES (new.id, new.subject, new.fromName || ' ' || new.fromAddress, new.snippet);
                END;
                CREATE TRIGGER message_ad AFTER DELETE ON message BEGIN
                    DELETE FROM messageSearch WHERE messageId = old.id;
                END;
                CREATE TRIGGER message_au AFTER UPDATE OF subject, fromName, fromAddress, snippet ON message BEGIN
                    DELETE FROM messageSearch WHERE messageId = old.id;
                    INSERT INTO messageSearch(messageId, subject, sender, snippet)
                    VALUES (new.id, new.subject, new.fromName || ' ' || new.fromAddress, new.snippet);
                END;
                """)
        }
        migrator.registerMigration("v2") { db in
            try db.create(table: "messageBody") { t in
                t.primaryKey("messageId", .text).references("message", onDelete: .cascade)
                t.column("html", .text)
                t.column("text", .text)
            }
        }
        migrator.registerMigration("v3") { db in
            // Bodies stored before inline pictures were embedded: download them again on next open.
            try db.execute(sql: "DELETE FROM messageBody WHERE html LIKE '%cid:%'")
        }
        migrator.registerMigration("v4") { db in
            try db.alter(table: "messageBody") { t in
                t.add(column: "to", .text).notNull().defaults(to: "[]")
                t.add(column: "cc", .text).notNull().defaults(to: "[]")
                t.add(column: "internetMessageId", .text)
                t.add(column: "referencesHeader", .text)
            }
            // Stored bodies lack the headers replies need: download them again on next open.
            try db.execute(sql: "DELETE FROM messageBody")
        }
        migrator.registerMigration("v5") { db in
            try db.alter(table: "messageBody") { t in
                t.add(column: "attachments", .text).notNull().defaults(to: "[]")
            }
            // Only messages with files need their attachment list.
            try db.execute(sql: "DELETE FROM messageBody WHERE messageId IN (SELECT id FROM message WHERE hasAttachments = 1)")
        }
        return migrator
    }
}

// MARK: - Writes (sync engine)

extension AppDatabase {
    public func save(_ account: Account) throws {
        try writer.write { db in try account.save(db) }
    }

    public func deleteAccount(id: String) throws {
        _ = try writer.write { db in try Account.deleteOne(db, key: id) }
    }

    public func replaceFolders(_ folders: [RemoteFolder], accountId: String) throws {
        try writer.write { db in
            let keep = Set(folders.map { Folder.localId(accountId: accountId, remoteId: $0.remoteId) })
            try Folder.filter(Column("accountId") == accountId && !keep.contains(Column("id"))).deleteAll(db)
            for f in folders {
                try Folder(accountId: accountId, remoteId: f.remoteId, name: f.name, role: f.role).save(db)
            }
        }
    }

    public func save(_ body: MessageBody) throws {
        try writer.write { db in try body.save(db) }
    }

    /// Local half of a user action. Returns the messages it touched, as they were before.
    @discardableResult
    public func applyLocally(_ action: MessageAction, messageIds: [String]) throws -> [Message] {
        try writer.write { db in
            let messages = try Message.fetchAll(db, keys: messageIds)
            let ids = messages.map(\.id)
            switch action {
            case .setRead(let read):
                try Message.filter(keys: ids).updateAll(db, Column("isRead").set(to: read))
            case .setFlagged(let flagged):
                try Message.filter(keys: ids).updateAll(db, Column("isFlagged").set(to: flagged))
            case .archive, .trash:
                let inboxOnly = action == .archive ? " AND folderId IN (SELECT id FROM folder WHERE role = 'inbox')" : ""
                for id in ids {
                    try db.execute(sql: "DELETE FROM messageFolder WHERE messageId = ?" + inboxOnly, arguments: [id])
                    if try MessageFolder.filter(Column("messageId") == id).fetchCount(db) == 0 {
                        _ = try Message.deleteOne(db, key: id)
                    }
                }
            }
            return messages
        }
    }

    /// Applies one batch and stores its cursor atomically: a crash never leaves a cursor ahead of the data.
    public func apply(_ batch: SyncBatch, accountId: String) throws {
        try writer.write { db in
            for remote in batch.upserted {
                let message = Message(accountId: accountId, remoteId: remote.remoteId, threadId: remote.threadId,
                                      subject: remote.subject, fromName: remote.fromName, fromAddress: remote.fromAddress,
                                      date: remote.date, snippet: remote.snippet, isRead: remote.isRead,
                                      isFlagged: remote.isFlagged, hasAttachments: remote.hasAttachments)
                try message.save(db)
                try MessageFolder.filter(Column("messageId") == message.id).deleteAll(db)
                for folderRemoteId in remote.folderRemoteIds {
                    let folderId = Folder.localId(accountId: accountId, remoteId: folderRemoteId)
                    guard try Folder.exists(db, key: folderId) else { continue }
                    try MessageFolder(messageId: message.id, folderId: folderId).insert(db)
                }
            }
            for unlink in batch.unlinked {
                let messageId = Message.localId(accountId: accountId, remoteId: unlink.messageRemoteId)
                let folderId = Folder.localId(accountId: accountId, remoteId: unlink.folderRemoteId)
                try MessageFolder.filter(Column("messageId") == messageId && Column("folderId") == folderId).deleteAll(db)
                if try MessageFolder.filter(Column("messageId") == messageId).fetchCount(db) == 0 {
                    _ = try Message.deleteOne(db, key: messageId)
                }
            }
            let deletedIds = batch.deletedRemoteIds.map { Message.localId(accountId: accountId, remoteId: $0) }
            try Message.deleteAll(db, keys: deletedIds)
            if let cursor = batch.newCursor {
                try db.execute(sql: "UPDATE account SET syncCursor = ? WHERE id = ?", arguments: [cursor, accountId])
            }
        }
    }
}

// MARK: - Reads (UI)

public struct MessageQuery: Sendable, Hashable {
    public var accountId: String?
    public var role: FolderRole?
    public var flaggedOnly: Bool
    public var search: String
    public var limit: Int

    public init(accountId: String? = nil, role: FolderRole? = .inbox, flaggedOnly: Bool = false, search: String = "", limit: Int = 500) {
        self.accountId = accountId
        self.role = role
        self.flaggedOnly = flaggedOnly
        self.search = search
        self.limit = limit
    }
}

extension AppDatabase {
    public func accounts() throws -> [Account] {
        try writer.read { db in try Account.order(Column("email")).fetchAll(db) }
    }

    public func account(id: String) throws -> Account? {
        try writer.read { db in try Account.fetchOne(db, key: id) }
    }

    public func folders(accountId: String) throws -> [Folder] {
        try writer.read { db in try Folder.filter(Column("accountId") == accountId).fetchAll(db) }
    }

    public func message(id: String) throws -> Message? {
        try writer.read { db in try Message.fetchOne(db, key: id) }
    }

    public func body(messageId: String) throws -> MessageBody? {
        try writer.read { db in try MessageBody.fetchOne(db, key: messageId) }
    }

    public func messages(_ query: MessageQuery) throws -> [Message] {
        try writer.read { db in try Self.fetchMessages(db, query) }
    }

    public static func fetchMessages(_ db: Database, _ query: MessageQuery) throws -> [Message] {
        var sql = "SELECT DISTINCT message.* FROM message"
        var conditions: [String] = []
        var arguments: StatementArguments = []
        if let role = query.role {
            sql += " JOIN messageFolder ON messageFolder.messageId = message.id JOIN folder ON folder.id = messageFolder.folderId"
            conditions.append("folder.role = ?")
            _ = arguments.append(contentsOf: [role.rawValue])
        }
        if let accountId = query.accountId {
            conditions.append("message.accountId = ?")
            _ = arguments.append(contentsOf: [accountId])
        }
        if query.flaggedOnly {
            conditions.append("message.isFlagged = 1")
        }
        if let pattern = Self.ftsPrefixPattern(query.search) {
            conditions.append("message.id IN (SELECT messageId FROM messageSearch WHERE messageSearch MATCH ?)")
            _ = arguments.append(contentsOf: [pattern])
        }
        if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
        sql += " ORDER BY message.date DESC LIMIT ?"
        _ = arguments.append(contentsOf: [query.limit])
        return try Message.fetchAll(db, sql: sql, arguments: arguments)
    }

    /// `foo bar` becomes `"foo"* "bar"*`: every word must match as a prefix. Quotes keep user input literal.
    static func ftsPrefixPattern(_ text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
        guard !words.isEmpty else { return nil }
        return words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"*" }.joined(separator: " ")
    }

    public func unreadCount(role: FolderRole, accountId: String?) throws -> Int {
        try writer.read { db in try Self.fetchUnreadCount(db, role: role, accountId: accountId) }
    }

    static func fetchUnreadCount(_ db: Database, role: FolderRole, accountId: String?) throws -> Int {
            var sql = """
                SELECT COUNT(DISTINCT message.id) FROM message
                JOIN messageFolder ON messageFolder.messageId = message.id
                JOIN folder ON folder.id = messageFolder.folderId
                WHERE folder.role = ? AND message.isRead = 0
                """
            var arguments: StatementArguments = [role.rawValue]
            if let accountId {
                sql += " AND message.accountId = ?"
                _ = arguments.append(contentsOf: [accountId])
            }
            return try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
    }
}
