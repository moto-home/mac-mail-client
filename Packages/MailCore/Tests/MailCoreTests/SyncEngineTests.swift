import Foundation
import Testing
@testable import MailCore

struct FakeProvider: MailProvider {
    struct Failure: Error {}
    var folders: [RemoteFolder] = [RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)]
    var batches: [String?: SyncBatch]
    var fails = false

    func fetchFolders() async throws -> [RemoteFolder] {
        if fails { throw Failure() }
        return folders
    }

    func fetchChanges(since cursor: String?, deliver: @Sendable (SyncBatch) async throws -> Void) async throws {
        try await deliver(batches[cursor] ?? SyncBatch())
    }

    func fetchBody(remoteId: String) async throws -> RemoteBody {
        if fails { throw Failure() }
        return RemoteBody(html: "<p>Body of \(remoteId)</p>")
    }

    func perform(_ action: MessageAction, remoteIds: [String]) async throws {
        if fails { throw Failure() }
    }

    func send(_ message: OutgoingMessage) async throws {
        if fails { throw Failure() }
    }

    func fetchAttachment(remoteId: String, attachmentId: String) async throws -> Data { Data() }
}

@Suite struct SyncEngineTests {
    func makeDatabase() throws -> AppDatabase {
        let db = try AppDatabase.inMemory()
        try db.save(Account(id: "a1", kind: .gmail, email: "me@example.com", displayName: "Me"))
        return db
    }

    func remote(_ id: String) -> RemoteMessage {
        RemoteMessage(remoteId: id, folderRemoteIds: ["INBOX"], subject: id, fromName: "X", fromAddress: "x@example.com",
                      date: Date(), snippet: "")
    }

    @Test func firstSyncThenIncrementalSyncUsesStoredCursor() async throws {
        let db = try makeDatabase()
        let engine = SyncEngine(database: db)
        await engine.register(FakeProvider(batches: [
            nil: SyncBatch(upserted: [remote("m1")], newCursor: "c1"),
            "c1": SyncBatch(upserted: [remote("m2")], deletedRemoteIds: ["m1"], newCursor: "c2")
        ]), accountId: "a1")

        await engine.sync(accountId: "a1")
        #expect(try db.messages(MessageQuery()).map(\.remoteId) == ["m1"])

        await engine.sync(accountId: "a1")
        #expect(try db.messages(MessageQuery()).map(\.remoteId) == ["m2"])
        #expect(try db.account(id: "a1")?.syncCursor == "c2")
        #expect(await engine.status["a1"] == .idle)
    }

    @Test func failureIsReportedAndLeavesDataUntouched() async throws {
        let db = try makeDatabase()
        let engine = SyncEngine(database: db)
        await engine.register(FakeProvider(batches: [:], fails: true), accountId: "a1")
        await engine.sync(accountId: "a1")
        guard case .failed = await engine.status["a1"] else {
            Issue.record("expected failed status")
            return
        }
        #expect(try db.account(id: "a1")?.syncCursor == nil)
    }

    @Test func batchesAreStoredAsTheyArriveAndCursorComesLast() async throws {
        struct TwoStep: MailProvider {
            let db: AppDatabase
            func fetchFolders() async throws -> [RemoteFolder] { [RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)] }
            func fetchChanges(since cursor: String?, deliver: @Sendable (SyncBatch) async throws -> Void) async throws {
                try await deliver(SyncBatch(upserted: [RemoteMessage(remoteId: "m1", folderRemoteIds: ["INBOX"], subject: "1",
                                                                     fromName: "X", fromAddress: "x@example.com", date: Date(), snippet: "")]))
                // The first batch is already visible, the cursor not yet.
                #expect(try db.messages(MessageQuery()).count == 1)
                #expect(try db.account(id: "a1")?.syncCursor == nil)
                try await deliver(SyncBatch(newCursor: "done"))
            }
            func fetchBody(remoteId: String) async throws -> RemoteBody { RemoteBody() }
            func perform(_ action: MessageAction, remoteIds: [String]) async throws {}
            func send(_ message: OutgoingMessage) async throws {}
            func fetchAttachment(remoteId: String, attachmentId: String) async throws -> Data { Data() }
        }
        let db = try makeDatabase()
        let engine = SyncEngine(database: db)
        await engine.register(TwoStep(db: db), accountId: "a1")
        await engine.sync(accountId: "a1")
        #expect(try db.account(id: "a1")?.syncCursor == "done")
    }

    @Test func bodyIsDownloadedOnceThenReadFromTheDatabase() async throws {
        let db = try makeDatabase()
        let engine = SyncEngine(database: db)
        await engine.register(FakeProvider(batches: [nil: SyncBatch(upserted: [remote("m1")], newCursor: "c1")]), accountId: "a1")
        await engine.sync(accountId: "a1")
        let body = try await engine.body(messageId: "a1/m1")
        #expect(body.html == "<p>Body of m1</p>")
        // Stored: still available once the account can no longer reach its server.
        await engine.unregister(accountId: "a1")
        #expect(try await engine.body(messageId: "a1/m1") == body)
        await #expect(throws: BodyError.messageNotFound) { try await engine.body(messageId: "a1/none") }
    }

    @Test func bodyGoesAwayWithItsMessage() async throws {
        let db = try makeDatabase()
        try db.replaceFolders([RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)], accountId: "a1")
        try db.apply(SyncBatch(upserted: [remote("m1")]), accountId: "a1")
        try db.save(MessageBody(messageId: "a1/m1", html: nil, text: "Hello"))
        try db.apply(SyncBatch(upserted: [remote("m1")]), accountId: "a1")
        #expect(try db.body(messageId: "a1/m1")?.text == "Hello", "an update keeps the body")
        try db.apply(SyncBatch(deletedRemoteIds: ["m1"]), accountId: "a1")
        #expect(try db.body(messageId: "a1/m1") == nil)
    }

    @Test func actionsChangeTheDatabaseAtOnce() async throws {
        let db = try makeDatabase()
        try db.replaceFolders([RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox),
                               RemoteFolder(remoteId: "Label_1", name: "Work", role: .custom)], accountId: "a1")
        var labelled = remote("m2")
        labelled.folderRemoteIds = ["INBOX", "Label_1"]
        try db.apply(SyncBatch(upserted: [remote("m1"), labelled, remote("m3")]), accountId: "a1")
        let engine = SyncEngine(database: db)
        await engine.register(FakeProvider(batches: [:]), accountId: "a1")

        try await engine.perform(.setRead(true), messageIds: ["a1/m1"])
        try await engine.perform(.setFlagged(true), messageIds: ["a1/m1"])
        #expect(try db.message(id: "a1/m1")?.isRead == true)
        #expect(try db.message(id: "a1/m1")?.isFlagged == true)

        // Archive leaves other labels; a message in no folder any more is gone until the next sync places it.
        try await engine.perform(.archive, messageIds: ["a1/m1", "a1/m2"])
        #expect(try db.messages(MessageQuery(role: .inbox)).map(\.remoteId) == ["m3"])
        #expect(try db.message(id: "a1/m1") == nil)
        #expect(try db.messages(MessageQuery(role: .custom)).map(\.remoteId) == ["m2"])

        try await engine.perform(.trash, messageIds: ["a1/m2"])
        #expect(try db.message(id: "a1/m2") == nil)
    }

    @Test func serverFailureIsReported() async throws {
        let db = try makeDatabase()
        try db.replaceFolders([RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox)], accountId: "a1")
        try db.apply(SyncBatch(upserted: [remote("m1")]), accountId: "a1")
        let engine = SyncEngine(database: db)
        await engine.register(FakeProvider(batches: [:], fails: true), accountId: "a1")
        await #expect(throws: FakeProvider.Failure.self) { try await engine.perform(.setRead(true), messageIds: ["a1/m1"]) }
    }
}
