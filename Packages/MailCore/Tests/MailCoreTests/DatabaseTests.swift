import Foundation
import Testing
@testable import MailCore

@Suite struct DatabaseTests {
    let db: AppDatabase
    let account = Account(id: "a1", kind: .gmail, email: "me@example.com", displayName: "Me")

    init() throws {
        db = try AppDatabase.inMemory()
        try db.save(account)
        try db.replaceFolders([
            RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox),
            RemoteFolder(remoteId: "SENT", name: "Sent", role: .sent)
        ], accountId: "a1")
    }

    func message(_ id: String, folders: [String] = ["INBOX"], subject: String = "Hello", minutesAgo: Double = 0,
                 isRead: Bool = false) -> RemoteMessage {
        RemoteMessage(remoteId: id, folderRemoteIds: folders, subject: subject, fromName: "Ana Pop",
                      fromAddress: "ana@example.com", date: Date(timeIntervalSince1970: 1_000_000 - minutesAgo * 60),
                      snippet: "Snippet for \(id)", isRead: isRead)
    }

    @Test func applyInsertsMessagesNewestFirstAndStoresCursor() throws {
        try db.apply(SyncBatch(upserted: [message("m1", minutesAgo: 10), message("m2")], newCursor: "42"), accountId: "a1")
        let inbox = try db.messages(MessageQuery(role: .inbox))
        #expect(inbox.map(\.remoteId) == ["m2", "m1"])
        #expect(try db.account(id: "a1")?.syncCursor == "42")
    }

    @Test func messagesAreFilteredByFolderRole() throws {
        try db.apply(SyncBatch(upserted: [message("m1"), message("m2", folders: ["SENT"])]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: .sent)).map(\.remoteId) == ["m2"])
        #expect(try db.messages(MessageQuery(role: nil)).count == 2)
    }

    @Test func upsertReplacesFolderLinksAndDeleteRemoves() throws {
        try db.apply(SyncBatch(upserted: [message("m1")]), accountId: "a1")
        try db.apply(SyncBatch(upserted: [message("m1", folders: ["SENT"])]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: .inbox)).isEmpty)
        try db.apply(SyncBatch(deletedRemoteIds: ["m1"]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: nil)).isEmpty)
    }

    @Test func nilCursorKeepsPreviousCursor() throws {
        try db.apply(SyncBatch(newCursor: "1"), accountId: "a1")
        try db.apply(SyncBatch(), accountId: "a1")
        #expect(try db.account(id: "a1")?.syncCursor == "1")
    }

    @Test func fullTextSearchMatchesPrefixesAndIgnoresDiacritics() throws {
        try db.apply(SyncBatch(upserted: [
            message("m1", subject: "Ofertă sală de conferințe"),
            message("m2", subject: "Weekend la munte")
        ]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: nil, search: "conf")).map(\.remoteId) == ["m1"])
        #expect(try db.messages(MessageQuery(role: nil, search: "oferta")).map(\.remoteId) == ["m1"])
        #expect(try db.messages(MessageQuery(role: nil, search: "ana munte")).map(\.remoteId) == ["m2"])
        #expect(try db.messages(MessageQuery(role: nil, search: "\"")).count == 2)
    }

    @Test func searchIndexFollowsUpdatesAndDeletes() throws {
        try db.apply(SyncBatch(upserted: [message("m1", subject: "Draft")]), accountId: "a1")
        try db.apply(SyncBatch(upserted: [message("m1", subject: "Final")]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: nil, search: "draft")).isEmpty)
        #expect(try db.messages(MessageQuery(role: nil, search: "final")).count == 1)
        try db.apply(SyncBatch(deletedRemoteIds: ["m1"]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: nil, search: "final")).isEmpty)
    }

    @Test func unreadCountPerRoleAndAccount() throws {
        try db.apply(SyncBatch(upserted: [message("m1"), message("m2", isRead: true), message("m3", folders: ["SENT"])]),
                     accountId: "a1")
        #expect(try db.unreadCount(role: .inbox, accountId: nil) == 1)
        #expect(try db.unreadCount(role: .inbox, accountId: "other") == 0)
    }

    @Test func removedFoldersAreDeletedWithTheirLinks() throws {
        try db.apply(SyncBatch(upserted: [message("m1", folders: ["SENT"])]), accountId: "a1")
        try db.replaceFolders([RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)], accountId: "a1")
        #expect(try db.folders(accountId: "a1").map(\.remoteId) == ["INBOX"])
        #expect(try db.messages(MessageQuery(role: .sent)).isEmpty)
    }

    @Test func unlinkDeletesOnlyMessagesNoFolderHolds() throws {
        try db.apply(SyncBatch(upserted: [message("m1", folders: ["INBOX", "SENT"]), message("m2")]), accountId: "a1")
        try db.apply(SyncBatch(unlinked: [.init(messageRemoteId: "m1", folderRemoteId: "INBOX"),
                                          .init(messageRemoteId: "m2", folderRemoteId: "INBOX")]), accountId: "a1")
        #expect(try db.messages(MessageQuery(role: nil)).map(\.remoteId) == ["m1"])
        #expect(try db.messages(MessageQuery(role: .sent)).map(\.remoteId) == ["m1"])
    }

    @Test func deletingAccountCascades() throws {
        try db.apply(SyncBatch(upserted: [message("m1")]), accountId: "a1")
        try db.deleteAccount(id: "a1")
        #expect(try db.messages(MessageQuery(role: nil)).isEmpty)
        #expect(try db.folders(accountId: "a1").isEmpty)
    }
}

@Suite struct ObservationTests {
    @Test func messageStreamEmitsAfterWrites() async throws {
        let db = try AppDatabase.inMemory()
        try db.save(Account(id: "a1", kind: .gmail, email: "me@example.com", displayName: "Me"))
        try db.replaceFolders([RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)], accountId: "a1")
        var iterator = db.messageStream(MessageQuery()).makeAsyncIterator()
        #expect(try await iterator.next()?.isEmpty == true)
        try db.apply(SyncBatch(upserted: [RemoteMessage(remoteId: "m1", folderRemoteIds: ["INBOX"], subject: "Hi",
                                                        fromName: "A", fromAddress: "a@example.com", date: Date(),
                                                        snippet: "")]), accountId: "a1")
        #expect(try await iterator.next()?.map(\.remoteId) == ["m1"])
    }
}
