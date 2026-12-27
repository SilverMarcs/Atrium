import Foundation

/// A new task opened on this device. The host doesn't create it until its
/// first prompt is sent, so opening one and backing out leaves nothing behind.
nonisolated struct TaskDraft: Identifiable, Equatable, Sendable {
    /// Makes asking the host to create the task again, after a lost reply,
    /// return the task it already created.
    let key = UUID()
    var workspaceID: UUID
    /// The agent the host creates the task with.
    var provider: AgentProvider
    var settings: TaskStartSettings?
    /// Where in the project's repository the task works. A folder that isn't
    /// a repository's main checkout has no choice; the task works in it.
    var checkout: TaskStartCheckout
    /// The order it sorts in while it stands in for its task.
    let createdAt = Date.now
    /// The host is creating the task for the first prompt.
    var isCreating = false
    /// The task the host created, which the draft stands in for until the
    /// task list shows it.
    var taskID: String?

    mutating func selectProvider(_ provider: AgentProvider) {
        guard self.provider != provider else { return }
        self.provider = provider
        // A permission mode means the same with either agent. Model settings don't.
        settings = settings?.permissionMode.map { TaskStartSettings(permissionMode: $0) }
    }

    private static let idPrefix = "draft-"

    /// Stands in for the task's ID on this device; never sent to the host.
    var id: String { Self.idPrefix + key.uuidString }

    /// Whether an ID is a draft's rather than one of the host's tasks.
    static func isDraftID(_ id: String) -> Bool {
        id.hasPrefix(idPrefix)
    }
}
