import SwiftUI
import MailCore

/// What a compose window opens with. Window values must be Codable and Hashable.
struct ComposeDraft: Codable, Hashable {
    var accountId: String?
    var message = OutgoingMessage()
}

struct ComposeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var accountId: String
    @State private var to: String
    @State private var cc: String
    @State private var bcc = ""
    @State private var subject: String
    @State private var text = ""
    @State private var isSending = false
    @State private var sendError: String?
    private let draft: OutgoingMessage

    init(draft: ComposeDraft) {
        self.draft = draft.message
        _accountId = State(initialValue: draft.accountId ?? "")
        _to = State(initialValue: draft.message.to.joined(separator: ", "))
        _cc = State(initialValue: draft.message.cc.joined(separator: ", "))
        _subject = State(initialValue: draft.message.subject)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Picker("From:", selection: $accountId) {
                    ForEach(model.summary.accounts.filter { $0.kind != .imap }) { account in
                        Text(account.email).tag(account.id)
                    }
                }
                TextField("To:", text: $to)
                TextField("Cc:", text: $cc)
                TextField("Bcc:", text: $bcc)
                TextField("Subject:", text: $subject)
            }
            .formStyle(.columns)
            .padding()
            Divider()
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(12)
            if let quoted = draft.quoted, draft.kind != .new {
                Divider()
                DisclosureGroup("Original message") {
                    ScrollView {
                        Text(quoted).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
                .padding(12)
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .navigationTitle(subject.isEmpty ? "New Message" : subject)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isSending {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Send", systemImage: "paperplane") { send() }
                        .keyboardShortcut("d", modifiers: [.command, .shift])
                        .disabled(recipients(to).isEmpty || accountId.isEmpty)
                        .help("Send (⇧⌘D)")
                }
            }
        }
        .onAppear {
            if accountId.isEmpty { accountId = model.summary.accounts.first { $0.kind != .imap }?.id ?? "" }
        }
        .alert("Couldn't send the message", isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendError ?? "")
        }
    }

    private func recipients(_ field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { EmailAddress.parse(String($0)).address }
            .filter { $0.contains("@") }
    }

    private func send() {
        var message = draft
        message.to = recipients(to)
        message.cc = recipients(cc)
        message.bcc = recipients(bcc)
        message.subject = subject
        message.text = text
        isSending = true
        Task {
            do {
                try await model.send(message, accountId: accountId)
                dismiss()
            } catch {
                sendError = error.localizedDescription
            }
            isSending = false
        }
    }
}
