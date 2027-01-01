import SwiftUI

/// Where the new chat starts, as the app's new chat shows above its
/// composer: the host, the project, the checkout and the agent.
struct ShareNewChatPickers: View {
    let model: ShareModel

    var body: some View {
        if let host = model.newChatHost, let draft = model.newChatDraft {
            VStack(alignment: .leading, spacing: 0) {
                if model.hosts.count > 1 {
                    NewChatHostPicker(hosts: model.hosts, host: host) { model.openNewChat(in: $0) }
                }
                NewChatProjectPicker(host: host, draft: draft) { model.openNewChat(in: $0) }
                NewChatCheckoutPicker(host: host, draft: draft)
                NewChatAgentPicker(host: host, draft: draft)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .menuIndicator(.hidden)
            // The project folder's checkout, which the checkout picker reads.
            .task(id: GitScope(workspaceID: draft.workspaceID)) {
                await host.follow(.git(GitScope(workspaceID: draft.workspaceID)))
            }
        } else {
            Text(unavailableReason)
                .foregroundStyle(.secondary)
        }
    }

    private var unavailableReason: String {
        if model.hosts.contains(where: { $0.state == .connecting }) { return "Connecting…" }
        if !model.hosts.contains(where: \.isConnected) { return "None of your Macs can be reached right now." }
        return "Install Claude Code or Codex on your Mac and add a project to start a chat."
    }
}
