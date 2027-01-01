import SwiftUI

/// New Chat, then every host's chats as the app lists them: active, then
/// collapsed Snoozed and Settled sections. Tapping one picks it to send to.
struct ShareDestinationList: View {
    @Bindable var model: ShareModel
    @State private var isSnoozedExpanded = false
    @State private var isSettledExpanded = false

    var body: some View {
        let sections = TaskSections(model.matchingChats) { item in
            item.task.isSettled ? .settled : item.task.snoozedUntil != nil ? .snoozed : .active
        }
        let isSearching = !model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        List {
            if !isSearching && !model.hosts.isEmpty {
                Section {
                    row(for: .newChat) {
                        Label("New Chat", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if model.destination == .newChat {
                        ShareNewChatPickers(model: model)
                    }
                }
            }
            if !sections.active.isEmpty {
                Section("Chats") { rows(sections.active) }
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
        .listStyle(.insetGrouped)
        .contentMargins(.top, 10, for: .scrollContent)
        .scrollEdgeEffectStyle(.hard, for: .bottom)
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
            row(for: .chat(item.id)) {
                ShareChatRow(item: item, showsHost: model.showsHostNames)
            }
            .disabled(!canPrompt)
            .opacity(canPrompt ? 1 : 0.5)
        }
    }

    /// A row that picks where to send, ticked while it's picked.
    private func row(for destination: ShareModel.Destination, @ViewBuilder label: () -> some View) -> some View {
        let isSelected = model.destination == destination
        return Button {
            withAnimation { model.destination = destination }
        } label: {
            HStack {
                label()
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .fontWeight(.semibold)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
