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

/// Each host owns its own active order. Search results and pinned rows stay fixed.
struct ActiveTaskRows<Row: View>: View {
    let hosts: [HostClient]
    let tasks: [HostTask]
    let isSearching: Bool
    let row: (HostTask) -> Row

    var body: some View {
        if isSearching {
            ForEach(tasks, content: row)
        } else {
            ForEach(hosts) { host in
                let items = tasks.filter { $0.host === host }
                let movable = items.filter { $0.task.actions.contains(.reorder) }
                ForEach(items.filter { !$0.task.actions.contains(.reorder) }, content: row)
                ForEach(movable, content: row)
                    .onMove { source, destination in
                        let ids = source.map { movable[$0].task.id }
                        let next = movable.indices.dropFirst(destination).first { !source.contains($0) }
                        host.send(.moveTasks(ids: ids, before: next.map { movable[$0].task.id }))
                    }
            }
        }
    }
}
