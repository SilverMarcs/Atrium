import Foundation

extension HostClient {
    /// Start in the last project used on this host while it still exists.
    var defaultWorkspaceID: UUID? {
        let workspaces = tasks?.workspaces ?? []
        let last = NewChatDefaults.standard.lastWorkspaceID(on: id)
        return workspaces.first { $0.id == last }?.id ?? workspaces.first?.id
    }

    var canStartTask: Bool {
        isConnected && !availableProviders.isEmpty && tasks?.workspaces.isEmpty == false
    }

    func deletionMessage(for task: WireTask) -> String {
        tasks?.providers.first { $0.provider == task.provider }?.deletionMessage
            ?? "This permanently deletes the task and its agent history on \(name). This cannot be undone."
    }
}
