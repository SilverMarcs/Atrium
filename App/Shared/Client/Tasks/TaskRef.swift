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
    /// The drafts in its project's scratchpad, newest first.
    var scratchpad: [ScratchpadDraft] { workspace?.scratchpad ?? [] }
    /// Background shells this task's agent started that are still running.
    var backgroundSessions: [WireBackgroundSession] {
        workspace?.backgroundSessions.filter { $0.taskID == task.id } ?? []
    }
}

/// What a task screen reads its task again on: opening it, or a change to its
/// read state or status while it's open.
struct TaskReadTrigger: Equatable {
    let ref: TaskRef
    let isUnread: Bool
    let status: AgentThreadStatus

    init(_ item: HostTask) {
        ref = item.id
        isUnread = item.task.hasUnreadResult
        status = item.task.status
    }
}
