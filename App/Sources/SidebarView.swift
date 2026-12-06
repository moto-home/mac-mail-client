import AuthenticationServices
import SwiftUI
import MailCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var signingIn: AccountKind?

    var body: some View {
        @Bindable var model = model
        List {
            Section("Mailboxes") {
                ForEach(Mailbox.allCases) { mailbox in
                    Button {
                        model.mailbox = mailbox
                    } label: {
                        Label(mailbox.title, systemImage: mailbox.systemImage)
                            .badge(mailbox.role.flatMap { model.summary.unread[$0] } ?? 0)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(model.mailbox == mailbox ? Color.accentColor.opacity(0.18) : nil)
                }
            }
            Section("Accounts") {
                accountRow(id: nil, title: "All Accounts", subtitle: "Unified inbox", tint: .secondary)
                ForEach(model.summary.accounts) { account in
                    accountRow(id: account.id, title: account.displayName, subtitle: account.email, tint: account.kind.tint)
                        .contextMenu {
                            Button("Remove Account", role: .destructive) { model.removeAccount(account) }
                        }
                }
                Menu {
                    Button("Gmail") { signIn(.gmail) }
                    Button("Microsoft 365") { signIn(.microsoft365) }
                    Button("IMAP (coming soon)") {}.disabled(true)
                } label: {
                    Label(signingIn == nil ? "Add Account" : "Signing in…", systemImage: "plus.circle")
                }
                .menuStyle(.borderlessButton)
                .disabled(signingIn != nil)
            }
            Section("Coming Soon") {
                Label("Calendar", systemImage: "calendar").foregroundStyle(.secondary)
                Label("Contacts", systemImage: "person.crop.circle").foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }

    private func accountRow(id: String?, title: String, subtitle: String, tint: Color) -> some View {
        Button {
            model.accountId = id
        } label: {
            HStack(spacing: 10) {
                Circle().fill(tint).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
        .listRowBackground(model.accountId == id ? Color.accentColor.opacity(0.18) : nil)
    }

    private func signIn(_ kind: AccountKind) {
        signingIn = kind
        Task {
            defer { signingIn = nil }
            do {
                let provider = try model.oauthProvider(for: kind)
                let pkce = PKCE()
                let state = UUID().uuidString
                let callback = try await webAuthenticationSession.authenticate(
                    using: provider.authorizationURL(state: state, pkce: pkce),
                    callbackURLScheme: provider.callbackScheme,
                    preferredBrowserSession: .ephemeral
                )
                try await model.completeSignIn(kind: kind, provider: provider, callback: callback, state: state, pkce: pkce)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                // The user closed the sign-in window.
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }
}
