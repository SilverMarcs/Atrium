import SwiftUI

/// A task in a list that can span hosts, naming its host when it needs to.
struct TaskRow: View {
    let item: HostTask
    var snippet: String?
    var showsHost = false
    /// Whether its composer is recording, which iOS carries on with while
    /// the chat is closed.
    var isDictating = false
    @AppStorage(TaskRowHostLabel.key) private var hostLabel = TaskRowHostLabel.iconAndName

    var body: some View {
        let task = item.task
        TaskRowContent(
            title: task.title,
            snippet: snippet,
            projectName: task.projectName,
            projectIcon: WorkspaceIcon(item.workspace, on: item.host, size: 13, relativeTo: .subheadline),
            hostName: showsHost ? item.host.name : nil,
            hostSymbol: item.host.icon.symbolName,
            hostLabel: hostLabel,
            provider: task.provider,
            status: task.status,
            waitingOn: item.pendingRequests.first,
            hasUnreadResult: task.hasUnreadResult,
            isSettled: task.isSettled,
            snoozedUntil: task.isSettled ? nil : task.snoozedUntil,
            pullRequests: task.pullRequests,
            isDictating: isDictating
        )
    }
}
