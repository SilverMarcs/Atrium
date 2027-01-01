import SwiftUI

/// Pick a chat, or start a new one, then send what was shared from the
/// composer below the list.
struct ShareView: View {
    @State var model: ShareModel

    var body: some View {
        NavigationStack {
            ShareDestinationList(model: model)
                .navigationTitle("Send to Diffs")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Chats")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) { model.cancel() }
                    }
                }
                // The bar blurs the list scrolling behind the attachments and field.
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    ShareComposer(model: model)
                }
        }
        .task { await model.load() }
        // As hosts connect, the suggested chat and the new chat's defaults arrive.
        .onChange(of: model.chats.map(\.id), initial: true) {
            model.selectSuggestedChat()
        }
        .onChange(of: model.hosts.map(\.canStartTask)) {
            model.prepareNewChat()
        }
        // Covers the sheet closing some other way; a no-op after Send or Cancel.
        .onDisappear { model.cancel() }
    }
}
