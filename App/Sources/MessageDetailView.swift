import SwiftUI
import MailCore

struct MessageDetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.selectedMessage {
            VStack(alignment: .leading, spacing: 0) {
                MessageHeaderView(message: message, account: model.account(for: message))
                Divider()
                MessageContentView(message: message)
                    .id(message.id)
            }
        } else {
            ContentUnavailableView("Select a Message", systemImage: "envelope")
        }
    }
}

private struct MessageHeaderView: View {
    let message: Message
    let account: Account?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Text(initials(message.fromName))
                    .font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(account?.kind.tint ?? .gray))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(message.fromName).font(.headline)
                        Spacer()
                        Text(message.date, format: .dateTime.weekday().day().month().hour().minute())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(message.fromAddress).font(.caption).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(message.subject).font(.title2.bold()).textSelection(.enabled)
                if let account {
                    Label(account.email, systemImage: "circle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

/// Downloads the body on first open (later opens read it from the database) and shows it.
private struct MessageContentView: View {
    @Environment(AppModel.self) private var model
    let message: Message
    @State private var content: MessageBody?
    @State private var loadError: String?
    @State private var allowRemoteContent = false

    var body: some View {
        Group {
            if let content, let page = EmailHTML.document(for: content, allowRemoteContent: allowRemoteContent) {
                VStack(spacing: 0) {
                    if !content.attachments.isEmpty {
                        AttachmentsView(attachments: content.attachments, messageId: message.id)
                        Divider()
                    }
                    if EmailHTML.hasRemoteContent(content) && !allowRemoteContent {
                        remoteContentBar
                    }
                    EmailWebView(html: page)
                }
            } else {
                VStack(spacing: 0) {
                    if let content, !content.attachments.isEmpty {
                        AttachmentsView(attachments: content.attachments, messageId: message.id)
                        Divider()
                    }
                    snippet
                }
            }
        }
        .task {
            if !message.isRead { model.perform(.setRead(true), on: [message.id]) }
            do {
                content = try await model.syncEngine.body(messageId: message.id)
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private var remoteContentBar: some View {
        HStack {
            Label("Remote images are blocked to protect your privacy.", systemImage: "eye.slash")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Load Images") { allowRemoteContent = true }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// Shown while the body downloads, when it can't, or when the message has no body.
    private var snippet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if content == nil && loadError == nil {
                    ProgressView().controlSize(.small)
                }
                Text(message.snippet)
                    .font(.body)
                    .lineSpacing(4)
                    .foregroundStyle(content == nil && loadError == nil ? .secondary : .primary)
                    .textSelection(.enabled)
                if let loadError {
                    Label("Couldn't download the full message: \(loadError)", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
