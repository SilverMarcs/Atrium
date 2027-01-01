import SwiftUI

/// A chat as the app's task list shows it: its title and status, then its
/// project, the host it's on when several are paired, and its agent.
struct ShareChatRow: View {
    let item: HostTask
    let showsHost: Bool

    var body: some View {
        let task = item.task
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(task.title)
                    .lineLimit(1)
                Spacer()
                TaskStatusIndicator(
                    status: item.listedStatus, hasUnreadResult: task.hasUnreadResult,
                    isSettled: task.isSettled, waitingOn: item.pendingRequests.first
                )
                .controlSize(.mini)
                .font(.caption2)
            }
            HStack(spacing: 5) {
                WorkspaceIcon(item.workspace, on: item.host, size: 13, relativeTo: .subheadline)
                Text(task.projectName)
                    .lineLimit(1)
                if showsHost {
                    Label(item.host.name, systemImage: item.host.icon.symbolName)
                        .lineLimit(1)
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                ProviderIcon(provider: task.provider, isLive: task.status.isLive)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
