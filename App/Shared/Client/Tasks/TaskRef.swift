import Foundation

/// A task on one host. The same project can exist on several hosts, so
/// everything a client keeps across hosts is identified by host and local ID.
nonisolated struct TaskRef: Hashable, Codable, Sendable {
    var hostID: String
    var taskID: String
}

/// A project on one host.
nonisolated struct WorkspaceRef: Hashable, Codable, Sendable {
    var hostID: String
    var workspaceID: UUID
}

/// A row in a list spanning hosts: one host's task, with the host it's on.
@MainActor
struct HostTask: Identifiable {
    let host: HostClient
    let task: WireTask

    var id: TaskRef { TaskRef(hostID: host.id, taskID: task.id) }
    var workspace: WireWorkspace? { host.workspace(task.workspaceID) }
    /// T3 opens browsers and simulators against an existing project thread.
    var canPreview: Bool { task.workspaceID != nil && !TaskDraft.isDraftID(task.id) }

    var runningCount: Int {
        guard let id = task.workspaceID else { return 0 }
        return host.commands[id]?.count { $0.isRunning && ($0.taskID == nil || $0.taskID == task.id) } ?? 0
    }
}
