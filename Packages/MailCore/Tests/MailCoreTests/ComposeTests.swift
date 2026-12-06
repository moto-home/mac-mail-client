import Foundation
import Testing
@testable import MailCore

@Suite struct ComposeTests {
    let original = Message(accountId: "a1", remoteId: "m1", threadId: "t1", subject: "Offer", fromName: "Ana Pop",
                           fromAddress: "ana@x.ro", date: Date(timeIntervalSince1970: 1_800_000_000), snippet: "snip")
    let body = MessageBody(messageId: "a1/m1", html: "<p>Line one<br>Line &amp; two</p><style>p{}</style>", text: nil,
                           to: ["me@x.ro", "dan@x.ro"], cc: ["ANA@x.ro", "eva@x.ro"],
                           internetMessageId: "<m1@mail>", referencesHeader: "<root@mail>")

    @Test func replyAllAddressesEveryoneButMe() {
        let draft = OutgoingMessage.respond(.replyAll, to: original, body: body, ownAddress: "Me@x.ro")
        #expect(draft.to == ["ana@x.ro"])
        #expect(draft.cc == ["dan@x.ro", "eva@x.ro"])
        #expect(draft.subject == "Re: Offer")
        #expect(draft.references == "<root@mail> <m1@mail>")
        #expect(draft.inReplyTo == "<m1@mail>")
        #expect(draft.quoted?.hasSuffix("> Line one\n> Line & two") == true)
    }

    @Test func forwardStartsEmptyAndKeepsPrefixes() {
        let draft = OutgoingMessage.respond(.forward, to: original, body: nil, ownAddress: "me@x.ro")
        #expect(draft.to.isEmpty)
        #expect(draft.subject == "Fwd: Offer")
        #expect(draft.quoted?.contains("snip") == true)
        #expect(OutgoingMessage.prefixed("Re:", "RE: Offer") == "RE: Offer")
        #expect(OutgoingMessage.prefixed("Fwd:", "Fw: Offer") == "Fw: Offer")
    }

    @Test func mimeEncodesNonASCII() {
        let mime = MIMEMessage.plainText(OutgoingMessage(to: ["a@x.ro"], subject: "Mulțumesc", text: "Bună"))
        #expect(mime.contains("Subject: =?UTF-8?B?\(Data("Mulțumesc".utf8).base64EncodedString())?=\r\n"))
        #expect(mime.hasSuffix("\r\n\r\n\(Data("Bună".utf8).base64EncodedString())\r\n"))
    }

    @Test func addressListsRespectQuotes() {
        #expect(EmailAddress.list(#""Pop, Ion" <ion@x.ro>, ana@x.ro,  "#) == ["ion@x.ro", "ana@x.ro"])
        #expect(EmailAddress.list("") == [])
    }
}
