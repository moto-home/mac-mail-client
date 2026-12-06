import Foundation

/// Wraps a message body in a page that is safe to show in a web view:
/// a Content-Security-Policy allows no scripts, frames or forms, and no remote loads unless the user asks for them.
/// The web view also runs with JavaScript off; this policy is the second line.
public enum EmailHTML {
    public static func document(for body: MessageBody, allowRemoteContent: Bool = false) -> String? {
        if let html = body.html, !html.isEmpty {
            return page(content: html, allowRemoteContent: allowRemoteContent, colorScheme: "light")
        }
        if let text = body.text, !text.isEmpty {
            return page(content: "<div class=\"plain\">\(linkify(escape(text)))</div>", allowRemoteContent: false,
                        colorScheme: "light dark")
        }
        return nil
    }

    static func contentSecurityPolicy(allowRemoteContent: Bool) -> String {
        let remote = allowRemoteContent ? " https: http:" : ""
        return "default-src 'none'; img-src data: cid:\(remote); style-src 'unsafe-inline' data:\(remote); "
            + "font-src data:\(remote); form-action 'none'; base-uri 'none'"
    }

    /// HTML mail is designed for a light background, so it keeps one in Dark Mode; plain text follows the system.
    static func page(content: String, allowRemoteContent: Bool, colorScheme: String) -> String {
        """
        <!DOCTYPE html>
        <html><head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy(allowRemoteContent: allowRemoteContent))">
        <meta name="color-scheme" content="\(colorScheme)">
        <style>
        :root { color-scheme: \(colorScheme); }
        body { margin: 0; padding: 20px 40px 40px; font: 14px/1.5 -apple-system, sans-serif; overflow-wrap: anywhere; }
        img { max-width: 100%; height: auto; }
        .plain { white-space: pre-wrap; max-width: 680px; }
        </style>
        </head><body>
        \(content)
        </body></html>
        """
    }

    /// Whether the HTML loads anything from the network (tracking pixels, remote images or stylesheets).
    public static func hasRemoteContent(_ body: MessageBody) -> Bool {
        guard let html = body.html else { return false }
        return html.range(of: #"(src|background)\s*=\s*["']?\s*https?:|url\(\s*["']?\s*https?:|<link[^>]+href\s*=\s*["']?\s*https?:"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Turns web addresses in escaped plain text into links.
    static func linkify(_ escaped: String) -> String {
        escaped.replacingOccurrences(of: #"https?://[^\s<>"]+[^\s<>".,;:!?)\]]"#, with: "<a href=\"$0\">$0</a>",
                                     options: .regularExpression)
    }
}
