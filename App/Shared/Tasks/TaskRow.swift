import SwiftUI

/// A task in a list that can span hosts, naming its host when it needs to.
struct TaskRow: View {
    let item: HostTask
    var showsHost = false
    /// Whether its composer is recording, which iOS carries on with while
    /// the chat is closed.
    var isDictating = false
    @AppStorage(TaskRowHostLabel.key, store: .appGroup) private var hostLabel = TaskRowHostLabel.iconAndName

    var body: some View {
        let task = item.task
        TaskRowContent(
            title: task.title,
            projectName: task.projectName,
            hostName: showsHost ? item.host.name : nil,
            hostSymbol: item.host.icon.symbolName,
            hostLabel: hostLabel,
            provider: item.host.info(of: task.provider),
            status: item.listedStatus,
            waitingOn: item.pendingRequests.first,
            hasUnreadResult: task.hasUnreadResult,
            isSettled: task.isSettled,
            snoozedUntil: task.isSettled ? nil : task.snoozedUntil,
            pullRequests: task.pullRequests,
            backgroundShells: task.backgroundSessions.map(\.title),
            isDictating: isDictating
        ) {
            WorkspaceIcon(item.workspace, on: item.host, size: 13, relativeTo: .subheadline)
        }
    }
}
