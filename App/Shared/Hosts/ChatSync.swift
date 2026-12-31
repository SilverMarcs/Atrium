import SwiftUI

enum ChatSync: Equatable {
    case idle, waiting, updating, unreachable(String)

    var failure: String? {
        if case .unreachable(let message) = self { return message }
        return nil
    }
}

extension EnvironmentValues {
    @Entry var chatSync = ChatSync.idle
}

/// Keep one delay across the list and the chat, including the handoff from
/// reconnecting to receiving the first transcript update.
struct ChatSyncStatus: ViewModifier {
    let hosts: HostDirectory
    let chat: TaskRef?
    let showsList: Bool
    @State private var showsProgress = false
    @State private var unreachable: [String] = []

    func body(content: Content) -> some View {
        let host = hosts.host(chat?.hostID)
        var disconnected = showsList ? hosts.visibleHosts.filter { !$0.isConnected } : []
        if let host, !host.isConnected, !disconnected.contains(where: { $0.id == host.id }) {
            disconnected.append(host)
        }
        let ids = disconnected.map(\.id)
        let failed = !ids.isEmpty && unreachable == ids
        let refreshing = chat.map { host?.isRefreshingTranscript(in: $0.taskID) == true } ?? false
        let updating = (!ids.isEmpty && !failed) || refreshing
        // A blank chat needs immediate feedback. Skip reading the transcript
        // after refresh so streaming text never updates the toolbar.
        let status: ChatSync = if refreshing, let chat, host?.conversations.transcripts[chat.taskID] == nil {
            .updating
        } else if updating {
            showsProgress ? .updating : .waiting
        } else if failed {
            .unreachable(failure(for: disconnected))
        } else {
            .idle
        }

        return content
            .environment(\.chatSync, status)
            .task(id: updating) {
                showsProgress = false
                guard updating else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { showsProgress = true }
            }
            .task(id: ids) {
                unreachable = []
                guard !ids.isEmpty else { return }
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { unreachable = ids }
            }
    }

    private func failure(for hosts: [HostClient]) -> String {
        let name = hosts.count == 1 ? hosts[0].name : "\(hosts.count) hosts"
        #if os(iOS)
        return "Can’t reach \(name) · Pull to retry"
        #else
        return "Can’t reach \(name)"
        #endif
    }
}

struct ChatSyncProgress: ToolbarContent {
    let placement: ToolbarItemPlacement
    @Environment(\.chatSync) private var sync

    var body: some ToolbarContent {
        if sync == .updating {
            ToolbarItem(placement: placement) {
                ProgressView()
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
                    .accessibilityLabel("Updating chats")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}
