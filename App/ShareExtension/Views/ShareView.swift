import SwiftUI

/// Pick a chat, or start a new one, then send what was shared from the
/// composer below the list.
struct ShareView: View {
    @State var model: ShareModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationStack {
            ShareDestinationList(model: model)
                .navigationTitle("Choose a Chat")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Chats")
                .searchFocused($isSearchFocused)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) { model.cancel() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareNewChatButton(model: model)
                    }
                }
                // As in a chat, the glass floats over the list with nothing behind it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ShareComposer(model: model, isSearchFocused: isSearchFocused)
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
