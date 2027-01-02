import Foundation

@MainActor
func testNewChatDefaults() {
    let suite = "NewChatTests.\(UUID())"
    let storage = UserDefaults(suiteName: suite)!
    defer { storage.removePersistentDomain(forName: suite) }

    let a = WorkspaceRef(hostID: "mac", workspaceID: UUID())
    let b = WorkspaceRef(hostID: "mac", workspaceID: UUID())
    let remote = WorkspaceRef(hostID: "other", workspaceID: a.workspaceID)
    let model = AgentModel(id: "model", resolvedID: "model", name: "Model", summary: "",
                           reasoningEfforts: ["high"], supportsFastMode: true)
    let providers = [AgentProvider.codex, .claude].map {
        WireProvider(info: .known($0), isAvailable: true, models: [model], deletionMessage: "")
    }

    // Only the last project can inherit the old global choices.
    storage.set(a.hostID, forKey: "newTaskHost")
    storage.set([a.hostID: a.workspaceID.uuidString], forKey: "newTaskWorkspaces")
    storage.set("claude", forKey: "newTaskProvider")
    storage.set("current", forKey: "newTaskCheckout")
    let defaults = NewChatDefaults(storage)
    let first = defaults.draft(in: a, providers: providers)!
    precondition(first.provider == .claude && first.checkout == .current)
    let second = defaults.draft(in: b, providers: providers)!
    precondition(second.provider == .codex && second.checkout == .worktree)
    defaults.remember(second, on: b.hostID)
    let other = defaults.draft(in: remote, providers: providers)!
    precondition(other.provider == .codex && other.checkout == .worktree)
    defaults.remember(other, on: remote.hostID)

    let reopened = NewChatDefaults(storage)
    precondition(reopened.lastHostID == remote.hostID)
    precondition(reopened.lastWorkspaceID(on: a.hostID) == b.workspaceID)
    precondition(reopened.lastWorkspaceID(on: remote.hostID) == remote.workspaceID)

    // A picker move keeps the draft identity and drops incompatible model choices.
    var draft = reopened.draft(in: b, providers: providers)!
    draft.settings = TaskStartSettings(model: "model", reasoningEffort: "high", isFastMode: true, permissionMode: .supervised)
    let moved = reopened.draft(in: a, providers: providers, reusing: draft)!
    precondition(moved.id == draft.id && moved.workspaceID == a.workspaceID)
    precondition(moved.provider == .claude && moved.checkout == .current)
    precondition(moved.settings == TaskStartSettings(permissionMode: .supervised))
    var back = reopened.draft(in: b, providers: providers, reusing: moved)!
    precondition(back.provider == .codex && back.checkout == .worktree)
    back.selectProvider(.claude)
    back.checkout = .current
    precondition(reopened.draft(in: b, providers: providers, reusing: back) == back)
    precondition(reopened.draft(in: b, providers: providers)?.provider == .codex)

    // A task on screen can supply a model only when its provider matches.
    let shown = WireTask(id: "old", title: "", provider: .codex, status: .idle, projectName: "", path: "",
                         directory: "", workspaceID: a.workspaceID, updatedAt: .now, hasUnreadResult: false,
                         isSettled: false, supportsDeletion: true, actions: [], model: "model",
                         reasoningEffort: "high", isFastMode: true)
    let fromTask = reopened.draft(in: a, providers: providers, matching: shown, reusing: draft)!
    precondition(fromTask.provider == .claude && fromTask.checkout == .current && fromTask.settings == nil)
    // Returning from another chat in the same project keeps the unsent checkout choice.
    var edited = fromTask
    edited.checkout = .worktree
    let resumed = reopened.draft(in: a, providers: providers, matching: shown, reusing: edited)!
    precondition(resumed.id == edited.id && resumed.checkout == .worktree)

    var limited = providers
    limited[1].isAvailable = false
    let fallback = reopened.draft(in: a, providers: limited, matching: shown)!
    precondition(fallback.provider == .codex && fallback.checkout == .current)
    precondition(fallback.settings == TaskStartSettings(model: "model", reasoningEffort: "high", isFastMode: true))
    precondition(reopened.draft(in: a, providers: []) == nil)
    precondition(reopened.draft(in: a, providers: providers)?.provider == .claude)

    // Starting a new session changes only that project's choices.
    reopened.remember(back, on: b.hostID)
    let saved = NewChatDefaults(storage)
    let updated = saved.draft(in: b, providers: providers)!
    precondition(updated.provider == .claude && updated.checkout == .current)
    precondition(saved.draft(in: remote, providers: providers)?.provider == .codex)
    print("New chat defaults tests passed")
}
