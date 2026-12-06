import Foundation

/// A message to send. Plain text for now.
public struct OutgoingMessage: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case new, reply, replyAll, forward }

    public var kind: Kind
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    /// What the user wrote.
    public var text: String
    /// The message replied to or forwarded.
    public var originalRemoteId: String?
    public var threadId: String?
    public var inReplyTo: String?
    public var references: String?
    /// The original as quoted text, for servers that don't add it themselves (Gmail).
    public var quoted: String?

    public init(kind: Kind = .new, to: [String] = [], cc: [String] = [], bcc: [String] = [], subject: String = "",
                text: String = "", originalRemoteId: String? = nil, threadId: String? = nil, inReplyTo: String? = nil,
                references: String? = nil, quoted: String? = nil) {
        self.kind = kind
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.text = text
        self.originalRemoteId = originalRemoteId
        self.threadId = threadId
        self.inReplyTo = inReplyTo
        self.references = references
        self.quoted = quoted
    }

    /// A reply, reply-all or forward of `original`, sent from `ownAddress`.
    public static func respond(_ kind: Kind, to original: Message, body: MessageBody?, ownAddress: String) -> OutgoingMessage {
        let own = ownAddress.lowercased()
        var draft = OutgoingMessage(kind: kind, originalRemoteId: original.remoteId, threadId: original.threadId,
                                    inReplyTo: body?.internetMessageId,
                                    references: [body?.referencesHeader, body?.internetMessageId].compactMap { $0 }
                                        .joined(separator: " "))
        let text = body.map(PlainText.of) ?? original.snippet
        let date = original.date.formatted(date: .abbreviated, time: .shortened)
        switch kind {
        case .new:
            return OutgoingMessage()
        case .reply, .replyAll:
            draft.subject = prefixed("Re:", original.subject)
            draft.to = [original.fromAddress]
            if kind == .replyAll {
                var seen: Set<String> = [own, original.fromAddress.lowercased()]
                draft.cc = ((body?.to ?? []) + (body?.cc ?? [])).filter { seen.insert($0.lowercased()).inserted }
            }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }
            draft.quoted = "On \(date), \(original.fromName) <\(original.fromAddress)> wrote:\n" + lines.joined(separator: "\n")
        case .forward:
            draft.subject = prefixed("Fwd:", original.subject)
            draft.quoted = """
                ---------- Forwarded message ----------
                From: \(original.fromName) <\(original.fromAddress)>
                Date: \(date)
                Subject: \(original.subject)
                To: \((body?.to ?? []).joined(separator: ", "))

                \(text)
                """
        }
        return draft
    }

    /// Adds `Re:` or `Fwd:` unless the subject already starts with it.
    static func prefixed(_ prefix: String, _ subject: String) -> String {
        let aliases = prefix == "Re:" ? ["re:"] : ["fwd:", "fw:"]
        let lower = subject.lowercased()
        return aliases.contains { lower.hasPrefix($0) } ? subject : "\(prefix) \(subject)"
    }
}

/// Readable text from a message body, for quoting.
public enum PlainText {
    public static func of(_ body: MessageBody) -> String {
        if let text = body.text, !text.isEmpty { return text }
        return fromHTML(body.html ?? "")
    }

    static func fromHTML(_ html: String) -> String {
        var text = html
        let rules: [(String, String)] = [
            (#"(?is)<(style|script|head)[^>]*>.*?</\1>"#, ""),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)</(p|div|tr|h[1-6]|li|blockquote)>"#, "\n"),
            (#"<[^>]+>"#, ""),
            (#"[ \t]+"#, " "),
            (#" *\n *"#, "\n"),
            (#"\n{3,}"#, "\n\n")
        ]
        for (pattern, replacement) in rules {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        for (entity, character) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// RFC 5322 text for servers that take a raw message (Gmail).
public enum MIMEMessage {
    public static func plainText(_ message: OutgoingMessage) -> String {
        var headers: [String] = []
        if !message.to.isEmpty { headers.append("To: " + message.to.joined(separator: ", ")) }
        if !message.cc.isEmpty { headers.append("Cc: " + message.cc.joined(separator: ", ")) }
        if !message.bcc.isEmpty { headers.append("Bcc: " + message.bcc.joined(separator: ", ")) }
        headers.append("Subject: " + encodedWord(message.subject))
        if let inReplyTo = message.inReplyTo, !inReplyTo.isEmpty { headers.append("In-Reply-To: " + inReplyTo) }
        if let references = message.references, !references.isEmpty { headers.append("References: " + references) }
        headers += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64"]
        let text = [message.text, message.quoted].compactMap { $0 }.joined(separator: "\n\n")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let body = Data(text.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return headers.joined(separator: "\r\n") + "\r\n\r\n" + body + "\r\n"
    }

    /// Non-ASCII header text as an RFC 2047 encoded word.
    static func encodedWord(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { !$0.isASCII }) else { return text }
        return "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }
}
