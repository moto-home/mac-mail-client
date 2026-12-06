import Foundation

/// Pictures sent inside a message (logos, signatures) are referenced as `cid:<Content-ID>`.
/// They are stored in the body as data: URLs, so showing a message never needs the network.
public enum InlineImages {
    /// Larger inline parts are left out; they are attachments in all but name.
    public static let maxBytes = 5_000_000

    public struct Image: Sendable, Hashable {
        public var contentId: String
        public var mimeType: String
        public var data: Data

        public init(contentId: String, mimeType: String, data: Data) {
            self.contentId = contentId
            self.mimeType = mimeType
            self.data = data
        }
    }

    public static func references(in html: String) -> Bool {
        html.range(of: "cid:", options: .caseInsensitive) != nil
    }

    /// `<image001.png@01DA>` and `image001.png@01DA` name the same part.
    public static func normalize(_ contentId: String) -> String {
        contentId.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
    }

    public static func embed(_ images: [Image], in html: String) -> String {
        images.reduce(html) { html, image in
            let id = normalize(image.contentId)
            guard !id.isEmpty else { return html }
            return html.replacingOccurrences(of: "cid:" + id,
                                             with: "data:\(image.mimeType);base64,\(image.data.base64EncodedString())",
                                             options: .caseInsensitive)
        }
    }
}
