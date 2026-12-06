import Foundation
import Testing
@testable import MailCore

@Suite struct EmailHTMLTests {
    @Test func htmlIsWrappedInAStrictPolicy() throws {
        let page = try #require(EmailHTML.document(for: MessageBody(messageId: "m", html: "<p>Hi</p>", text: "Hi")))
        #expect(page.contains("<p>Hi</p>"))
        #expect(page.contains("default-src 'none'"))
        #expect(!page.contains("https:"))
        let remote = try #require(EmailHTML.document(for: MessageBody(messageId: "m", html: "<p>Hi</p>", text: nil),
                                                     allowRemoteContent: true))
        #expect(remote.contains("img-src data: cid: https: http:"))
    }

    @Test func plainTextIsEscapedAndLinked() throws {
        let page = try #require(EmailHTML.document(for: MessageBody(
            messageId: "m", html: nil, text: "<script>x</script> See https://example.com/a?b=1&c=2.")))
        #expect(page.contains("&lt;script&gt;x&lt;/script&gt;"))
        #expect(page.contains(#"<a href="https://example.com/a?b=1&amp;c=2">https://example.com/a?b=1&amp;c=2</a>."#))
    }

    @Test func emptyBodyHasNoPage() {
        #expect(EmailHTML.document(for: MessageBody(messageId: "m", html: "", text: nil)) == nil)
    }

    @Test func remoteContentDetection() {
        func has(_ html: String) -> Bool { EmailHTML.hasRemoteContent(MessageBody(messageId: "m", html: html, text: nil)) }
        #expect(has(#"<img src="https://t.example.com/p.gif">"#))
        #expect(has(#"<td style="background: url('http://x/y.png')">"#))
        #expect(has(#"<link rel="stylesheet" href="https://x/s.css">"#))
        #expect(!has(#"<a href="https://example.com">link</a><img src="cid:logo">"#))
    }
}

@Suite struct InlineImagesTests {
    @Test func cidReferencesBecomeDataURLs() {
        let html = #"<img src="cid:logo@x"><img src="CID:other">"#
        let out = InlineImages.embed([InlineImages.Image(contentId: "<logo@x>", mimeType: "image/png", data: Data([1, 2, 3]))], in: html)
        #expect(out == #"<img src="data:image/png;base64,AQID"><img src="CID:other">"#)
    }
}
