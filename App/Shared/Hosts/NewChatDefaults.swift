import Foundation

/// This device remembers where it last started a chat, and the choices it
/// last used in each project. Only a successfully created task updates them.
@MainActor
struct NewChatDefaults {
    static let standard = NewChatDefaults(.standard)

    private let defaults: UserDefaults
    private let hostKey = "newTaskHost"
    private let workspacesKey = "newTaskWorkspaces"
    private let providerKey = "provider"
    private let checkoutKey = "checkout"

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        // The old device-wide choices belong to the last project used.
        guard let hostID = lastHostID, let workspaceID = lastWorkspaceID(on: hostID) else { return }
        let key = projectKey(WorkspaceRef(hostID: hostID, workspaceID: workspaceID))
        guard defaults.object(forKey: key) == nil else { return }
        let previous = [
            providerKey: defaults.string(forKey: "newTaskProvider"),
            checkoutKey: defaults.string(forKey: "newTaskCheckout")
        ].compactMapValues { $0 }
        if !previous.isEmpty { defaults.set(previous, forKey: key) }
    }

    private func projectKey(_ workspace: WorkspaceRef) -> String {
        "newTaskDefaults.\(workspace.hostID).\(workspace.workspaceID.uuidString)"
    }

    var lastHostID: String? { defaults.string(forKey: hostKey) }

    func lastWorkspaceID(on hostID: String) -> UUID? {
        (defaults.dictionary(forKey: workspacesKey)?[hostID] as? String).flatMap(UUID.init(uuidString:))
    }

    func remember(_ draft: TaskDraft, on hostID: String) {
        let workspace = WorkspaceRef(hostID: hostID, workspaceID: draft.workspaceID)
        let key = projectKey(workspace)
        var saved = defaults.dictionary(forKey: key) ?? [:]
        saved[providerKey] = draft.provider.rawValue
        saved[checkoutKey] = draft.checkout.rawValue
        defaults.set(saved, forKey: key)

        var workspaces = defaults.dictionary(forKey: workspacesKey) ?? [:]
        workspaces[hostID] = draft.workspaceID.uuidString
        defaults.set(workspaces, forKey: workspacesKey)
        defaults.set(hostID, forKey: hostKey)
    }

    /// Picking a project and opening a new chat from a task use the same
    /// defaults. Only reuse a draft from the destination host.
    func draft(in workspace: WorkspaceRef, providers: [WireProvider], matching task: WireTask? = nil,
               reusing current: TaskDraft? = nil) -> TaskDraft? {
        if let current, current.workspaceID == workspace.workspaceID, task == nil,
           providers.contains(where: { $0.isAvailable && $0.provider == current.provider }) { return current }

        let saved = defaults.dictionary(forKey: projectKey(workspace))
        let preferred = (saved?[providerKey] as? String).flatMap(AgentProvider.init(rawValue:))
        let available = providers.filter(\.isAvailable)
        guard let agent = available.first(where: { $0.provider == preferred })
                ?? available.first(where: { $0.provider == task?.provider })
                ?? available.first else { return nil }
        let checkout = (saved?[checkoutKey] as? String).flatMap(TaskStartCheckout.init(rawValue:)) ?? .worktree

        var draft: TaskDraft
        if let current {
            draft = current
            if draft.workspaceID != workspace.workspaceID {
                draft.workspaceID = workspace.workspaceID
                draft.checkout = checkout
            }
            draft.selectProvider(agent.provider)
        } else {
            draft = TaskDraft(workspaceID: workspace.workspaceID, provider: agent.provider, checkout: checkout)
        }
        if let task {
            draft.settings = Self.startSettings(matching: task, agent: agent)
        }
        return draft
    }

    /// A task's model, effort and fast mode as a new task starts with them,
    /// or nil for its agent's defaults when the model is no longer offered.
    private static func startSettings(matching task: WireTask, agent: WireProvider) -> TaskStartSettings? {
        guard task.provider == agent.provider, let model = agent.models?.model(running: task.model) else { return nil }
        return TaskStartSettings(
            model: model.id,
            reasoningEffort: task.reasoningEffort.flatMap { model.reasoningEfforts.contains($0) ? $0 : nil },
            isFastMode: model.supportsFastMode && task.isFastMode == true
        )
    }
}
