import Foundation

/// A new task opened on this device. The host doesn't create it until its
/// first prompt is sent, so opening one and backing out leaves nothing behind.
nonisolated struct TaskDraft: Identifiable, Equatable, Sendable {
    /// Makes asking the host to create the task again, after a lost reply,
    /// return the task it already created.
    let key = UUID()
    var workspaceID: UUID
    /// Set only after choosing an account or model in the composer.
    var providerOverride: AgentProvider?
    /// Explicit user choices. Project defaults stay live until launch.
    var settings: TaskStartSettings?
    /// T3's projection for the current choices, for display only.
    var preview: WireTask?
    var previewRevision: UUID?
    /// Where in the project's repository the task works. A folder that isn't
    /// a repository's main checkout has no choice; the task works in it.
    var checkoutOverride: TaskStartCheckout?
    /// The host is creating the task for the first prompt.
    var isCreating = false
    /// The task the host created, which the draft stands in for until the
    /// task list shows it.
    var taskID: String?

    private static let idPrefix = "draft-"

    /// The runtime can project a draft under this ID without creating a thread.
    var id: String { Self.idPrefix + key.uuidString }

    /// Whether an ID is a draft's rather than one of the host's tasks.
    static func isDraftID(_ id: String) -> Bool {
        id.hasPrefix(idPrefix)
    }
}
