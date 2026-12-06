import Foundation
import Testing
@testable import MailCore

@Suite struct GraphProviderTests {
    let http = FakeHTTP()
    var provider: GraphProvider {
        GraphProvider(client: AuthorizedJSONClient(http: http, token: { "token" }),
                      now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    init() {
        http.on("/mailFolders/inbox", #"{"id":"F-IN","displayName":"Inbox"}"#)
        http.on("/mailFolders/sentitems", #"{"id":"F-SENT","displayName":"Sent Items"}"#)
        // drafts, archive, deleteditems, junkemail answer 404 from FakeHTTP and are skipped.
        http.on("/attachments", #"{"value":[]}"#)
    }

    func message(_ id: String, folder: String, subject: String = "Hi", read: Bool = false) -> String {
        """
        {"id":"\(id)","subject":"\(subject)","bodyPreview":"Preview","receivedDateTime":"2026-12-06T10:00:00Z",
         "isRead":\(read),"hasAttachments":true,"conversationId":"c\(id)","parentFolderId":"\(folder)",
         "from":{"emailAddress":{"name":"Michael Turner","address":"michael@example.com"}},"flag":{"flagStatus":"flagged"}}
        """
    }

    @Test func foldersSkipMissingWellKnownFolders() async throws {
        let folders = try await provider.fetchFolders()
        #expect(folders == [
            RemoteFolder(remoteId: "F-IN", name: "Inbox", role: .inbox),
            RemoteFolder(remoteId: "F-SENT", name: "Sent Items", role: .sent)
        ])
    }

    @Test func firstSyncFollowsPagesAndStoresDeltaLinks() async throws {
        http.on("/mailFolders/F-IN/messages/delta", query: "receivedDateTime ge", """
        {"value":[\(message("m1", folder: "F-IN"))],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$skiptoken=p2"}
        """)
        http.on("/mailFolders/F-IN/messages/delta", query: "skiptoken=p2", """
        {"value":[\(message("m2", folder: "F-IN", read: true))],"@odata.deltaLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$deltatoken=d-in"}
        """)
        http.on("/mailFolders/F-SENT/messages/delta", """
        {"value":[],"@odata.deltaLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-SENT/messages/delta?$deltatoken=d-sent"}
        """)
        let batch = try await provider.fetchChanges(since: nil)
        #expect(Set(batch.upserted.map(\.remoteId)) == ["m1", "m2"])
        let m1 = try #require(batch.upserted.first { $0.remoteId == "m1" })
        #expect(m1.fromName == "Michael Turner")
        #expect(m1.folderRemoteIds == ["F-IN"])
        #expect(m1.isFlagged && m1.hasAttachments && !m1.isRead)
        #expect(m1.date == (try Date("2026-12-06T10:00:00Z", strategy: .iso8601)))
        let links = try JSONDecoder().decode([String: String].self, from: Data(try #require(batch.newCursor).utf8))
        #expect(links["F-IN"]?.hasSuffix("deltatoken=d-in") == true)
        #expect(links["F-SENT"]?.hasSuffix("deltatoken=d-sent") == true)
        #expect(http.requests.contains { $0.value(forHTTPHeaderField: "Prefer") == "odata.maxpagesize=100" })
    }

    @Test func incrementalSyncHandlesRemovalsMovesAndPartialUpdates() async throws {
        let cursor = #"{"F-IN":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$deltatoken=d1","F-SENT":"https://graph.microsoft.com/v1.0/me/mailFolders/F-SENT/messages/delta?$deltatoken=s1"}"#
        http.on("/mailFolders/F-IN/messages/delta", query: "deltatoken=d1", """
        {"value":[
          {"id":"m1","@removed":{"reason":"deleted"}},
          {"id":"m2","@removed":{"reason":"deleted"}},
          {"id":"m3","isRead":true}
        ],"@odata.deltaLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$deltatoken=d2"}
        """)
        http.on("/mailFolders/F-SENT/messages/delta", query: "deltatoken=s1", """
        {"value":[\(message("m2", folder: "F-SENT"))],"@odata.deltaLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-SENT/messages/delta?$deltatoken=s2"}
        """)
        http.on("/messages/m3", message("m3", folder: "F-IN", subject: "Full", read: true))
        let batch = try await provider.fetchChanges(since: cursor)
        #expect(batch.deletedRemoteIds.isEmpty)
        #expect(Set(batch.unlinked) == [.init(messageRemoteId: "m1", folderRemoteId: "F-IN"),
                                        .init(messageRemoteId: "m2", folderRemoteId: "F-IN")])
        #expect(batch.upserted.first { $0.remoteId == "m2" }?.folderRemoteIds == ["F-SENT"])
        #expect(batch.upserted.first { $0.remoteId == "m3" }?.subject == "Full")
        #expect(batch.newCursor?.contains("deltatoken=d2") == true)
    }

    @Test func expiredDeltaTokenRestartsFolder() async throws {
        let cursor = #"{"F-IN":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$deltatoken=old"}"#
        http.on("/mailFolders/F-IN/messages/delta", query: "deltatoken=old", status: 410, #"{"error":{"code":"SyncStateNotFound"}}"#)
        http.on("/mailFolders/F-IN/messages/delta", query: "receivedDateTime ge", """
        {"value":[\(message("m1", folder: "F-IN"))],"@odata.deltaLink":"https://graph.microsoft.com/v1.0/me/mailFolders/F-IN/messages/delta?$deltatoken=new"}
        """)
        http.on("/mailFolders/F-SENT/messages/delta", #"{"value":[],"@odata.deltaLink":"https://x/delta?$deltatoken=s"}"#)
        let batch = try await provider.fetchChanges(since: cursor)
        #expect(batch.upserted.map(\.remoteId) == ["m1"])
        #expect(batch.newCursor?.contains("deltatoken=new") == true)
    }

    @Test func moveIntoAnEarlierFolderSurvivesTheLaterRemoval() async throws {
        // Inbox is synced before Sent: the message arrives in Inbox, then Sent reports it removed.
        let db = try AppDatabase.inMemory()
        try db.save(Account(id: "a1", kind: .microsoft365, email: "me@example.com", displayName: "Me"))
        http.on("/mailFolders/F-IN/messages/delta", """
        {"value":[\(message("m1", folder: "F-IN"))],"@odata.deltaLink":"https://x/delta?$deltatoken=i"}
        """)
        http.on("/mailFolders/F-SENT/messages/delta", """
        {"value":[{"id":"m1","@removed":{"reason":"deleted"}},{"id":"m9","@removed":{"reason":"deleted"}}],"@odata.deltaLink":"https://x/delta?$deltatoken=s"}
        """)
        let engine = SyncEngine(database: db)
        await engine.register(provider, accountId: "a1")
        await engine.sync(accountId: "a1")
        #expect(try db.messages(MessageQuery(role: .inbox)).map(\.remoteId) == ["m1"])
    }

    @Test func bodyAsksForHTML() async throws {
        http.on("/messages/m1", #"{"body":{"contentType":"html","content":"<p>Salut</p>"}}"#)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body == RemoteBody(html: "<p>Salut</p>"))
        let request = try #require(http.requests.first { $0.url?.path.hasSuffix("/messages/m1") == true })
        #expect(request.value(forHTTPHeaderField: "Prefer") == #"outlook.body-content-type="html""#)
        #expect(request.url?.query?.removingPercentEncoding == "$select=body,toRecipients,ccRecipients,internetMessageId")
    }

    @Test func plainTextBodyStaysText() async throws {
        http.on("/messages/m1", #"{"body":{"contentType":"text","content":"Salut"}}"#)
        #expect(try await provider.fetchBody(remoteId: "m1") == RemoteBody(text: "Salut"))
    }

    @Test func actionsPatchOrMove() async throws {
        http.on("/messages/m1", "{}")
        http.on("/messages/m1/move", "{}")
        try await provider.perform(.setFlagged(true), remoteIds: ["m1"])
        var request = try #require(http.requests.last)
        #expect(request.httpMethod == "PATCH")
        let flag = try jsonBody(request)
        #expect(flag == ["flag": ["flagStatus": "flagged"]] as NSDictionary)

        try await provider.perform(.trash, remoteIds: ["m1"])
        request = try #require(http.requests.last)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path.hasSuffix("/messages/m1/move") == true)
        let move = try jsonBody(request)
        #expect(move == ["destinationId": "deleteditems"] as NSDictionary)
    }

    @Test func inlinePicturesAreEmbedded() async throws {
        http.on("/messages/m1", #"{"body":{"contentType":"html","content":"<img src=\"cid:logo@x\">"}}"#)
        http.on("/messages/m1/attachments", #"{"value":[{"id":"A1","isInline":true,"contentType":"image/png","size":3},{"id":"A2","isInline":false,"size":3}]}"#)
        http.on("/messages/m1/attachments/A1", #"{"contentId":"logo@x","contentType":"image/png","contentBytes":"AQID"}"#)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.html == #"<img src="data:image/png;base64,AQID">"#)
        #expect(!http.requests.contains { $0.url?.path.hasSuffix("/attachments/A2") == true })
    }

    @Test func newMessageUsesSendMailAndReplyUsesTheOriginal() async throws {
        http.on("/sendMail", "")
        http.on("/messages/m1/reply", "")
        try await provider.send(OutgoingMessage(to: ["ana@x.ro"], subject: "Salut", text: "Text"))
        var json = try jsonBody(http.requests.last)
        #expect(json["saveToSentItems"] as? Bool == true)
        #expect((json["message"] as? NSDictionary)?["subject"] as? String == "Salut")

        try await provider.send(OutgoingMessage(kind: .replyAll, to: ["ana@x.ro"], cc: ["dan@x.ro"], subject: "Re: Salut",
                                                text: "Ok", originalRemoteId: "m1", quoted: "> old"))
        #expect(http.requests.last?.url?.path.hasSuffix("/messages/m1/reply") == true)
        json = try jsonBody(http.requests.last)
        #expect(json["comment"] as? String == "Ok")
        let cc = (json["message"] as? NSDictionary)?["ccRecipients"] as? [NSDictionary]
        #expect(cc == [["emailAddress": ["address": "dan@x.ro"]]])
    }

    @Test func filesAreListedAndDownloadedRaw() async throws {
        http.on("/messages/m1", #"{"body":{"contentType":"text","content":"See attached"}}"#)
        http.on("/messages/m1/attachments", #"{"value":[{"id":"A1","name":"offer.pdf","isInline":false,"contentType":"application/pdf","size":1234},{"id":"A2","isInline":true}]}"#)
        http.on("/messages/m1/attachments/A1/$value", "%PDF")
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.attachments == [Attachment(id: "A1", filename: "offer.pdf", mimeType: "application/pdf", size: 1234)])
        #expect(try await provider.fetchAttachment(remoteId: "m1", attachmentId: "A1") == Data("%PDF".utf8))
    }
}
