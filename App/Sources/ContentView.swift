import SwiftUI
import MailCore

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } content: {
            MessageListView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 380, max: 520)
        } detail: {
            MessageDetailView()
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search all accounts")
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

extension AccountKind {
    var tint: Color {
        switch self {
        case .gmail: Color(red: 0.91, green: 0.27, blue: 0.24)
        case .microsoft365: Color(red: 0.06, green: 0.42, blue: 0.74)
        case .imap: .gray
        }
    }
}
