import SwiftUI

/// Start a chat in one row on a wide canvas. Keep the host and checkout
/// beside their project when room permits, then wrap before clipping labels.
struct NewChatPicker: View {
    let hosts: HostDirectory
    let host: HostClient
    let draft: TaskDraft

    var body: some View {
        ViewThatFits(in: .vertical) {
            pickers
            ScrollView { pickers }
        }
        .task(id: GitScope(workspaceID: draft.workspaceID)) {
            await host.follow(.git(GitScope(workspaceID: draft.workspaceID)))
        }
    }

    private var pickers: some View {
        VStack(alignment: .leading, spacing: 0) {
            let available = host.availableProviders(in: draft.workspaceID)
            let provider = draft.providerOverride ?? host.displayedTask(draft.id)?.provider
            if !available.contains(where: { $0.id == provider?.id }) {
                Label(
                    available.isEmpty
                        ? "Set up a provider in T3 Code on \(host.name)."
                        : "Choose an available provider on \(host.name).",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .padding(.bottom, 6)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { location; session }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 20) { location }
                    HStack(spacing: 20) { session }
                }
                VStack(alignment: .leading, spacing: 0) {
                    location
                    session
                }
            }
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .padding(.horizontal)
        .padding(.bottom, 8)
        #else
        .padding(.leading, 31)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
        #endif
    }

    @ViewBuilder private var location: some View {
        if hosts.hosts.count > 1 || !host.isLocal {
            NewChatHostPicker(hosts: hosts, host: host)
        }
        NewChatProjectPicker(hosts: hosts, host: host, draft: draft)
            .foregroundStyle(.primary)
    }

    @ViewBuilder private var session: some View {
        NewChatCheckoutPicker(host: host, draft: draft)
        NewChatAgentPicker(host: host, draft: draft)
    }
}
