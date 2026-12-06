import Foundation
import Testing
@testable import MailCore

/// Answers requests by path (and an optional query fragment) with canned JSON or a status code.
final class FakeHTTP: HTTPClient, @unchecked Sendable {
    struct Route { let path: String; let queryContains: String?; let status: Int; let body: String }
    private let lock = NSLock()
    private var routes: [Route] = []
    private(set) var requests: [URLRequest] = []

    func on(_ path: String, query: String? = nil, status: Int = 200, _ body: String) {
        lock.withLock { routes.append(Route(path: path, queryContains: query, status: status, body: body)) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let route: Route? = lock.withLock {
            requests.append(request)
            return routes.last { route in
                url.path.hasSuffix(route.path)
                    && (route.queryContains.map { (url.query?.removingPercentEncoding ?? "").contains($0) } ?? true)
            }
        }
        let status = route?.status ?? 404
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data((route?.body ?? "{}").utf8), response)
    }
}

/// The JSON object a request sent as its body.
func jsonBody(_ request: URLRequest?) throws -> NSDictionary {
    let data = try #require(request?.httpBody)
    return try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
}

@Suite struct GmailProviderTests {
    let http = FakeHTTP()
    var provider: GmailProvider { GmailProvider(client: AuthorizedJSONClient(http: http, token: { "token" })) }

    func message(_ id: String, labels: [String], subject: String = "Hi", from: String = "\\\"Ana Pop\\\" <ana@example.com>") -> String {
        let labelJSON = labels.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"id":"\(id)","threadId":"t\(id)","labelIds":[\(labelJSON)],"snippet":"Tom &amp; Jerry&#39;s",
         "internalDate":"1700000000000","payload":{"mimeType":"multipart/mixed","headers":[
         {"name":"From","value":"\(from)"},{"name":"Subject","value":"\(subject)"}]}}
        """
    }

    @Test func foldersMapSystemAndUserLabels() async throws {
        http.on("/labels", #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"},{"id":"UNREAD","name":"UNREAD","type":"system"},{"id":"Label_1","name":"Receipts","type":"user"}]}"#)
        let folders = try await provider.fetchFolders()
        #expect(folders == [
            RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox),
            RemoteFolder(remoteId: "Label_1", name: "Receipts", role: .custom)
        ])
    }

    @Test func fullSyncListsMessagesAndStoresProfileHistoryId() async throws {
        http.on("/profile", #"{"emailAddress":"me@gmail.com","historyId":"100"}"#)
        http.on("/messages", #"{"messages":[{"id":"m1"},{"id":"m2"}]}"#)
        http.on("/messages/m1", message("m1", labels: ["INBOX", "UNREAD", "STARRED"]))
        http.on("/messages/m2", status: 404, "{}")
        let batch = try await provider.fetchChanges(since: nil)
        #expect(batch.newCursor == "100")
        #expect(batch.deletedRemoteIds == ["m2"])
        let m1 = try #require(batch.upserted.first)
        #expect(m1.fromName == "Ana Pop")
        #expect(m1.fromAddress == "ana@example.com")
        #expect(m1.snippet == "Tom & Jerry's")
        #expect(!m1.isRead)
        #expect(m1.isFlagged)
        #expect(m1.hasAttachments)
        #expect(m1.date == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token" })
    }

    @Test func incrementalSyncAppliesHistory() async throws {
        http.on("/history", query: "startHistoryId=100", """
        {"history":[
          {"messagesAdded":[{"message":{"id":"m3"}}]},
          {"labelsRemoved":[{"message":{"id":"m1"}}]},
          {"messagesAdded":[{"message":{"id":"m4"}}]},
          {"messagesDeleted":[{"message":{"id":"m4"}},{"message":{"id":"m9"}}]}
        ],"historyId":"120"}
        """)
        http.on("/messages/m1", message("m1", labels: []))
        http.on("/messages/m3", message("m3", labels: ["INBOX"]))
        let batch = try await provider.fetchChanges(since: "100")
        #expect(batch.newCursor == "120")
        #expect(Set(batch.upserted.map(\.remoteId)) == ["m1", "m3"])
        #expect(Set(batch.deletedRemoteIds) == ["m4", "m9"])
        #expect(batch.upserted.first { $0.remoteId == "m1" }?.isRead == true)
    }

    @Test func expiredHistoryIdFallsBackToFullSync() async throws {
        http.on("/history", status: 404, #"{"error":{"code":404}}"#)
        http.on("/profile", #"{"emailAddress":"me@gmail.com","historyId":"500"}"#)
        http.on("/messages", #"{"messages":[]}"#)
        let batch = try await provider.fetchChanges(since: "1")
        #expect(batch.newCursor == "500")
    }

    @Test func otherErrorsPropagate() async throws {
        http.on("/history", status: 401, #"{"error":{"code":401}}"#)
        await #expect(throws: HTTPStatusError.self) { try await provider.fetchChanges(since: "1") }
    }

    @Test func addressParsing() {
        let quoted = EmailAddress.parse("\"Pop, Ana\" <ana@example.com>")
        #expect(quoted.name == "Pop, Ana")
        #expect(quoted.address == "ana@example.com")
        #expect(EmailAddress.parse("ana@example.com").name == "ana@example.com")
        #expect(EmailAddress.parse("<ana@example.com>").name == "ana@example.com")
    }

    @Test func endToEndThroughSyncEngine() async throws {
        let db = try AppDatabase.inMemory()
        try db.save(Account(id: "a1", kind: .gmail, email: "me@gmail.com", displayName: "Me"))
        http.on("/labels", #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"}]}"#)
        http.on("/profile", #"{"emailAddress":"me@gmail.com","historyId":"7"}"#)
        http.on("/messages", #"{"messages":[{"id":"m1"}]}"#)
        http.on("/messages/m1", message("m1", labels: ["INBOX"], subject: "Weekend plans"))
        let engine = SyncEngine(database: db)
        await engine.register(provider, accountId: "a1")
        await engine.sync(accountId: "a1")
        #expect(try db.messages(MessageQuery(role: .inbox, search: "weekend")).map(\.remoteId) == ["m1"])
        #expect(try db.account(id: "a1")?.syncCursor == "7")
    }

    static func b64url(_ text: String, encoding: String.Encoding = .utf8) -> String {
        text.data(using: encoding)!.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    @Test func bodyWalksTheMimeTreeAndSkipsAttachments() async throws {
        let html = Self.b64url("<p>Bună ziua ?></p>")
        // windows-1250 has the cedilla letters (ţ, ş), not the comma-below ones.
        let text = Self.b64url("Mul\u{0163}umesc, \u{015F}tii?", encoding: .windowsCP1250)
        let file = Self.b64url("<p>not this</p>")
        http.on("/messages/m1", query: "format=full", """
        {"id":"m1","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"multipart/alternative","parts":[
            {"mimeType":"text/plain","headers":[{"name":"Content-Type","value":"text/plain; charset=\\"windows-1250\\""}],"body":{"data":"\(text)"}},
            {"mimeType":"text/html","body":{"data":"\(html)"}}
          ]},
          {"mimeType":"text/html","filename":"page.html","body":{"data":"\(file)"}}
        ]}}
        """)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.html == "<p>Bună ziua ?></p>")
        #expect(body.text == "Mul\u{0163}umesc, \u{015F}tii?")
    }

    @Test func largeBodyPartIsFetchedSeparately() async throws {
        http.on("/messages/m1", query: "format=full", """
        {"id":"m1","payload":{"mimeType":"text/html","body":{"attachmentId":"A1"}}}
        """)
        http.on("/messages/m1/attachments/A1", #"{"data":"\#(Self.b64url("<b>big</b>"))"}"#)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.html == "<b>big</b>")
        #expect(body.text == nil)
    }


    @Test func labelActionsUseBatchModify() async throws {
        http.on("/messages/batchModify", "")
        try await provider.perform(.archive, remoteIds: ["m1", "m2"])
        let request = http.requests.last
        #expect(request?.httpMethod == "POST")
        #expect(try jsonBody(request) == ["ids": ["m1", "m2"], "addLabelIds": [String](), "removeLabelIds": ["INBOX"]] as NSDictionary)
        try await provider.perform(.setRead(false), remoteIds: ["m1"])
        #expect(try jsonBody(http.requests.last)["addLabelIds"] as? [String] == ["UNREAD"])
    }

    @Test func trashUsesTheTrashEndpoint() async throws {
        http.on("/messages/m1/trash", "{}")
        try await provider.perform(.trash, remoteIds: ["m1"])
        #expect(http.requests.last?.url?.path.hasSuffix("/messages/m1/trash") == true)
        http.on("/messages/m2/trash", status: 403, "{}")
        await #expect(throws: HTTPStatusError.self) { try await provider.perform(.trash, remoteIds: ["m2"]) }
    }

    @Test func inlinePicturesAreEmbedded() async throws {
        let html = Self.b64url(#"<img src="cid:logo@x">"#)
        http.on("/messages/m1", query: "format=full", """
        {"id":"m1","payload":{"mimeType":"multipart/related","parts":[
          {"mimeType":"text/html","body":{"data":"\(html)"}},
          {"mimeType":"image/png","filename":"logo.png","headers":[{"name":"Content-ID","value":"<logo@x>"}],"body":{"attachmentId":"IMG"}}
        ]}}
        """)
        http.on("/messages/m1/attachments/IMG", #"{"data":"AQID"}"#)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.html == #"<img src="data:image/png;base64,AQID">"#)
    }

    @Test func headersForRepliesComeWithTheBody() async throws {
        http.on("/messages/m1", query: "format=full", """
        {"id":"m1","payload":{"mimeType":"text/plain","headers":[
          {"name":"To","value":"\\"Pop, Ion\\" <ion@x.ro>, ana@x.ro"},{"name":"Cc","value":"Dan <dan@x.ro>"},
          {"name":"Message-ID","value":"<abc@mail>"},{"name":"References","value":"<root@mail>"}],
          "body":{"data":"\(Self.b64url("Hi"))"}}}
        """)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.to == ["ion@x.ro", "ana@x.ro"])
        #expect(body.cc == ["dan@x.ro"])
        #expect(body.internetMessageId == "<abc@mail>")
        #expect(body.referencesHeader == "<root@mail>")
        #expect(body.text == "Hi")
    }

    @Test func sendPostsRawMessageInItsThread() async throws {
        http.on("/messages/send", "{}")
        let reply = OutgoingMessage(kind: .reply, to: ["ana@x.ro"], subject: "Re: Hi", text: "Ok", threadId: "t1",
                                    inReplyTo: "<abc@mail>")
        try await provider.send(reply)
        let json = try jsonBody(http.requests.last)
        #expect(json["threadId"] as? String == "t1")
        let raw = try #require(json["raw"] as? String)
        let mime = String(decoding: try #require(GmailProvider.base64URLDecode(raw)), as: UTF8.self)
        #expect(mime.contains("To: ana@x.ro\r\n"))
        #expect(mime.contains("In-Reply-To: <abc@mail>\r\n"))
    }

    @Test func filesAreListedButInlinePicturesAreNot() async throws {
        let html = Self.b64url(#"<img src="cid:logo@x">"#)
        http.on("/messages/m1", query: "format=full", """
        {"id":"m1","payload":{"mimeType":"multipart/mixed","parts":[
          {"mimeType":"text/html","body":{"data":"\(html)"}},
          {"mimeType":"image/png","filename":"logo.png","headers":[{"name":"Content-ID","value":"<logo@x>"}],"body":{"attachmentId":"IMG","size":3}},
          {"mimeType":"application/pdf","filename":"offer.pdf","body":{"attachmentId":"PDF","size":1234}}
        ]}}
        """)
        http.on("/messages/m1/attachments/IMG", #"{"data":"AQID"}"#)
        http.on("/messages/m1/attachments/PDF", #"{"data":"\#(Self.b64url("%PDF"))"}"#)
        let body = try await provider.fetchBody(remoteId: "m1")
        #expect(body.attachments == [Attachment(id: "PDF", filename: "offer.pdf", mimeType: "application/pdf", size: 1234)])
        #expect(try await provider.fetchAttachment(remoteId: "m1", attachmentId: "PDF") == Data("%PDF".utf8))
    }
}
