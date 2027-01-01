import SwiftUI

/// Every host's chats in the app's own rows and sections:
/// active, then collapsed Snoozed and Settled. Tapping one picks it to send
/// to, highlighted as the app's list highlights the open chat.
struct ShareDestinationList: View {
    @Bindable var model: ShareModel
    @State private var isSnoozedExpanded = false
    @State private var isSettledExpanded = false

    var body: some View {
        let sections = TaskSections(model.matchingChats) { item in
            item.task.isSettled ? .settled : item.task.snoozedUntil != nil ? .snoozed : .active
        }
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        List(selection: $model.destination.animation()) {
            if !sections.active.isEmpty {
                Section { rows(sections.active) }
            }
            if !sections.snoozed.isEmpty {
                Section("Snoozed", isExpanded: isSearching ? .constant(true) : $isSnoozedExpanded.animation()) {
                    rows(sections.snoozed)
                }
            }
            if !sections.settled.isEmpty {
                Section("Settled", isExpanded: isSearching ? .constant(true) : $isSettledExpanded.animation()) {
                    rows(sections.settled)
                }
            }
            let unreachable = model.hosts.filter { !$0.isConnected }
            if !unreachable.isEmpty {
                Section("Hosts") {
                    ForEach(unreachable) { HostLabel(host: $0) }
                }
            }
        }
        .disabled(model.isSending)
        .listStyle(.sidebar)
        .scrollDismissesKeyboard(.immediately)
        .contentMargins(.top, 10, for: .scrollContent)
        .overlay {
            if model.hosts.isEmpty {
                ContentUnavailableView(
                    "No Macs Paired",
                    systemImage: "desktopcomputer",
                    description: Text("Open Diffs and pair it with a Mac to share to its chats.")
                )
            } else if isSearching && sections.isEmpty {
                ContentUnavailableView.search(text: model.searchText)
            } else if !model.hasLoadedChats && model.hosts.allSatisfy({ $0.state == .connecting }) {
                ProgressView("Connecting…")
            }
        }
    }

    private func rows(_ items: [HostTask]) -> some View {
        ForEach(items) { item in
            let canPrompt = item.task.actions.contains(.prompt)
            TaskRow(item: item, showsHost: model.showsHostNames)
                .opacity(canPrompt ? 1 : 0.5)
                .tag(ShareModel.Destination.chat(item.id))
                .selectionDisabled(!canPrompt)
        }
    }
}
