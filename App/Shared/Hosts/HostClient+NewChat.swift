import Foundation

extension HostClient {
    var defaultWorkspaceID: UUID? {
        tasks?.workspaces.first { $0.defaultDraft != nil }?.id
    }

    var canStartTask: Bool { isConnected && defaultWorkspaceID != nil }

    func availableProviders(in workspaceID: UUID) -> [AgentProvider] {
        providers(at: workspace(workspaceID)?.path).filter(\.isAvailable).map(\.provider)
    }

    func checkout(for draft: TaskDraft) -> TaskStartCheckout {
        draft.checkoutOverride ?? workspace(draft.workspaceID)?.defaultCheckout ?? .current
    }

    func deletionMessage(for task: WireTask) -> String {
        tasks?.providers.first { $0.provider.id == task.provider.id }?.deletionMessage
            ?? "This permanently deletes the task and its agent history on \(name). This cannot be undone."
    }
}
