import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MailCore

/// Attached files under the message header. Click opens a file; the context menu saves it.
struct AttachmentsView: View {
    @Environment(AppModel.self) private var model
    let attachments: [Attachment]
    let messageId: String
    @State private var busy: Set<Attachment.ID> = []
    @State private var failure: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    Button { run(attachment) { try await open($0) } } label: { chip(attachment) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Open") { run(attachment) { try await open($0) } }
                            Button("Save to Downloads") { run(attachment) { try await saveToDownloads($0) } }
                            Button("Save As…") { run(attachment) { try await saveAs($0) } }
                        }
                        .help("Click to open. Right-click to save.")
                }
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 10)
        }
        .alert("Couldn't get the attachment", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func chip(_ attachment: Attachment) -> some View {
        HStack(spacing: 6) {
            if busy.contains(attachment.id) {
                ProgressView().controlSize(.small).frame(width: 20, height: 20)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: attachment.mimeType) ?? .data))
                    .resizable().frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(attachment.filename).font(.callout).lineLimit(1)
                Text(Int64(attachment.size), format: .byteCount(style: .file)).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
        .frame(maxWidth: 240)
    }

    private func run(_ attachment: Attachment, _ work: @escaping (Attachment) async throws -> Void) {
        guard !busy.contains(attachment.id) else { return }
        busy.insert(attachment.id)
        Task {
            do { try await work(attachment) } catch { failure = error.localizedDescription }
            busy.remove(attachment.id)
        }
    }

    /// Downloads into the app's temporary folder once per session, then hands the file to its app.
    private func open(_ attachment: Attachment) async throws {
        NSWorkspace.shared.open(try await cachedFile(attachment))
    }

    private func saveToDownloads(_ attachment: Attachment) async throws {
        let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let destination = Self.uniqueURL(in: downloads, filename: Self.safeFilename(attachment.filename))
        try FileManager.default.copyItem(at: try await cachedFile(attachment), to: destination)
        NSWorkspace.shared.activateFileViewerSelecting([destination])
    }

    private func saveAs(_ attachment: Attachment) async throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.safeFilename(attachment.filename)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let data = try Data(contentsOf: try await cachedFile(attachment))
        try data.write(to: destination, options: .atomic)
    }

    private func cachedFile(_ attachment: Attachment) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Attachments", isDirectory: true)
            .appendingPathComponent("\(String(messageId.hashValue, radix: 36))-\(String(Self.safeFilename(attachment.id).prefix(40)))",
                                    isDirectory: true)
        let file = folder.appendingPathComponent(Self.safeFilename(attachment.filename))
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let data = try await model.syncEngine.attachment(attachment, messageId: messageId)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return file
    }

    /// A sender chooses the name: keep it to one plain path component.
    static func safeFilename(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Attachment" : cleaned
    }

    static func uniqueURL(in folder: URL, filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = folder.appendingPathComponent(filename)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
    }
}
