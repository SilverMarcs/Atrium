import SwiftUI

/// Chooses where a new chat starts, above the composer.
struct NewChatPicker: View {
    let hosts: HostDirectory
    let host: HostClient
    let draft: TaskDraft

    var body: some View {
        // Only a new chat needs this scroll view. Around an empty composer
        // accessory it would consume the detail pane's entire safe area.
        ViewThatFits(in: .vertical) {
            pickers
            ScrollView { pickers }
        }
    }

    private var addFolder: ((URL) -> Void)? {
        guard host.isLocal else { return nil }
        return { url in Task { await hosts.openNewChat(inFolder: url, on: host) } }
    }

    private var pickers: some View {
        VStack(alignment: .leading, spacing: 0) {
            if host.availableProviders.isEmpty {
                Text("Install Claude Code or Codex on \(host.name) to start a chat.")
                    .foregroundStyle(.secondary)
                    .padding(.bottom)
            }
            if hosts.hosts.count > 1 || !host.isLocal {
                NewChatHostPicker(hosts: hosts.hosts, host: host) { hosts.openNewChat(in: $0) }
            }
            NewChatProjectPicker(host: host, draft: draft, addFolder: addFolder) { hosts.openNewChat(in: $0) }
            NewChatCheckoutPicker(host: host, draft: draft)
            NewChatAgentPicker(host: host, draft: draft)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuIndicator(.hidden)
        #if os(macOS)
        .padding(.horizontal)
        .padding(.bottom, 12.5)
        #else
        // Its icons line up with the timeline's text: the timeline's 15 pt
        // margin and 16 more.
        .padding(.leading, 31)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
        #endif
        // The project folder's own checkout, which the checkout picker reads
        // whichever worktree the project's pages show.
        .task(id: GitScope(workspaceID: draft.workspaceID)) {
            await host.follow(.git(GitScope(workspaceID: draft.workspaceID)))
        }
    }
}
