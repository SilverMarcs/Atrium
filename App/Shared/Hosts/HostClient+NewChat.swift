import Foundation

/// Where this device starts new tasks: on the host, in the project, with the
/// agent and in the checkout it last started one with.
extension HostClient {
    private static let newTaskProviderKey = "newTaskProvider"
    private static let newTaskWorkspacesKey = "newTaskWorkspaces"
    static let newTaskHostKey = "newTaskHost"
    private static let newTaskCheckoutKey = "newTaskCheckout"

    /// The agent a new task starts with: the one this device last started a
    /// task with, while the host has it enabled, else the host's first.
    var defaultProvider: AgentProvider? {
        let last = UserDefaults.standard.string(forKey: Self.newTaskProviderKey).flatMap(AgentProvider.init(rawValue:))
        return availableProviders.first { $0 == last } ?? availableProviders.first
    }

    /// The project a new task starts in: the one this device last started a
    /// task in on this host, while the host still has it, else its first.
    var defaultWorkspaceID: UUID? {
        let workspaces = tasks?.workspaces ?? []
        let last = (UserDefaults.standard.dictionary(forKey: Self.newTaskWorkspacesKey)?[id] as? String).flatMap(UUID.init(uuidString:))
        return workspaces.first { $0.id == last }?.id ?? workspaces.first?.id
    }

    /// Where a new task works in its project's repository: where this device
    /// last started one, else in a new worktree.
    var defaultCheckout: TaskStartCheckout {
        UserDefaults.standard.string(forKey: Self.newTaskCheckoutKey).flatMap(TaskStartCheckout.init(rawValue:)) ?? .worktree
    }

    /// Whether a new task can start here, with an agent and a project to start it in.
    var canStartTask: Bool {
        isConnected && defaultProvider != nil && defaultWorkspaceID != nil
    }

    /// The next new chat starts where this one did.
    func rememberNewTask(_ draft: TaskDraft) {
        var workspaces = UserDefaults.standard.dictionary(forKey: Self.newTaskWorkspacesKey) ?? [:]
        workspaces[id] = draft.workspaceID.uuidString
        UserDefaults.standard.set(workspaces, forKey: Self.newTaskWorkspacesKey)
        UserDefaults.standard.set(id, forKey: Self.newTaskHostKey)
        UserDefaults.standard.set(draft.provider.rawValue, forKey: Self.newTaskProviderKey)
        UserDefaults.standard.set(draft.checkout.rawValue, forKey: Self.newTaskCheckoutKey)
    }

    func deletionMessage(for task: WireTask) -> String {
        tasks?.providers.first { $0.provider == task.provider }?.deletionMessage
            ?? "This permanently deletes the task and its agent history on \(name). This cannot be undone."
    }
}
