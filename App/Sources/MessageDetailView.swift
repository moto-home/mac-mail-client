import SwiftUI
import MailCore

struct MessageDetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.selectedMessage {
            let account = model.account(for: message)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 14) {
                        Text(initials(message.fromName))
                            .font(.headline).foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(account?.kind.tint ?? .gray))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(message.fromName).font(.headline)
                                Spacer()
                                Text(message.date, format: .dateTime.weekday().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text(message.fromAddress).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(message.subject).font(.title2.bold())
                        if let account {
                            Label(account.email, systemImage: "circle.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    // Phase 1 replaces the snippet with the full body, rendered safely.
                    Text(message.snippet)
                        .font(.body)
                        .lineSpacing(4)
                        .frame(maxWidth: 680, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("Select a Message", systemImage: "envelope")
        }
    }

    private func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}
