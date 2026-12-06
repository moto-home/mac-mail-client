#if DEBUG
import Foundation
import MailCore

extension AppModel {
    /// Fills the local store with made-up messages so the UI can be tried without real accounts.
    func loadSampleData() {
        let now = Date()
        let accounts: [(Account, [RemoteMessage])] = [
            (Account(id: "sample-gmail", kind: .gmail, email: "personal@example.com", displayName: "Personal"), [
                RemoteMessage(remoteId: "g1", folderRemoteIds: ["INBOX"], subject: "Mountain weekend: are we in?",
                              fromName: "Anna Parker", fromAddress: "anna.parker@example.com",
                              date: now.addingTimeInterval(-3_600),
                              snippet: "I found a lovely cabin for Saturday to Sunday. Two rooms are still free."),
                RemoteMessage(remoteId: "g2", folderRemoteIds: ["INBOX"], subject: "10 tips for winter photography",
                              fromName: "Photo Magazine", fromAddress: "newsletter@example.com",
                              date: now.addingTimeInterval(-86_400 * 3),
                              snippet: "Low light, snow and contrast: how to use them to your advantage.", isRead: true),
                RemoteMessage(remoteId: "g3", folderRemoteIds: ["SENT"], subject: "Re: Mountain weekend: are we in?",
                              fromName: "Me", fromAddress: "personal@example.com", date: now.addingTimeInterval(-1_800),
                              snippet: "Sounds great, go ahead and book the room.", isRead: true)
            ]),
            (Account(id: "sample-m365", kind: .microsoft365, email: "work@example.com", displayName: "Work"), [
                RemoteMessage(remoteId: "o1", folderRemoteIds: ["INBOX"], subject: "Conference room proposal",
                              fromName: "Michael Turner", fromAddress: "michael.turner@example.com",
                              date: now.addingTimeInterval(-600),
                              snippet: "Attached is version 3 of the proposal, with the audio system included.",
                              isFlagged: true, hasAttachments: true),
                RemoteMessage(remoteId: "o2", folderRemoteIds: ["INBOX"], subject: "Scheduled maintenance Saturday, 10 PM",
                              fromName: "IT Team", fromAddress: "it@example.com", date: now.addingTimeInterval(-86_400),
                              snippet: "The file server will be unavailable for about two hours.", isRead: true)
            ])
        ]
        do {
            for (account, messages) in accounts {
                try database.save(account)
                try database.replaceFolders([
                    RemoteFolder(remoteId: "INBOX", name: "Inbox", role: .inbox),
                    RemoteFolder(remoteId: "SENT", name: "Sent", role: .sent)
                ], accountId: account.id)
                try database.apply(SyncBatch(upserted: messages), accountId: account.id)
            }
        } catch {
            errorMessage = "Could not load sample data: \(error.localizedDescription)"
        }
    }
}
#endif
