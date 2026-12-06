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

    func fetchChanges(since cursor: String?) async throws -> SyncBatch {
        batches[cursor] ?? SyncBatch()
    }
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
}
