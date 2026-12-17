import Foundation

extension HostClient {
    /// Opens a new task in a project. The host creates it once its first
    /// prompt is sent, so leaving it unsent leaves nothing behind.
    /// - Returns: The draft's ID.
    func openDraft(in workspaceID: UUID, sourceThreadID: String?) -> String {
        let settings = sourceThreadID.map { TaskStartSettings(sourceThreadID: $0) }
        let draft = TaskDraft(workspaceID: workspaceID, settings: settings)
        drafts[draft.id] = draft
        previewDraft(draft)
        // A new task has no messages to load.
        conversations.pages[draft.id] = T3TranscriptPage()
        return draft.id
    }

    /// A new task's draft until it has a conversation, while it shows where
    /// it starts above the composer.
    func newChatDraft(_ id: String) -> TaskDraft? {
        guard conversations.pages[id]?.messages.isEmpty == true,
              conversations.pendingPrompts[id]?.isEmpty != false else { return nil }
        return drafts[id]
    }

    /// A draft whose first prompt hasn't been sent, which can still change.
    func unsentDraft(_ id: String) -> TaskDraft? {
        drafts[id].flatMap { !$0.isCreating && $0.taskID == nil ? $0 : nil }
    }

    /// Changes a draft's project, agent, settings or checkout until its first prompt is sent.
    func updateDraft(_ id: String, _ update: (inout TaskDraft) -> Void) {
        guard var draft = unsentDraft(id) else { return }
        update(&draft)
        if draft.workspaceID != drafts[id]?.workspaceID || draft.providerOverride != drafts[id]?.providerOverride {
            draft.preview = nil
        }
        drafts[id] = draft
        previewDraft(draft)
    }

    /// Resolve with the same T3 project preferences and provider capabilities
    /// as dispatch. Ignore late replies after switching projects or agents.
    func previewDraft(_ draft: TaskDraft) {
        guard !draft.isCreating, draft.taskID == nil else { return }
        // Unmodified drafts already follow T3's live workspace projection.
        if draft.providerOverride == nil, draft.settings == nil || draft.settings == TaskStartSettings() {
            drafts[draft.id]?.previewRevision = nil
            drafts[draft.id]?.preview = nil
            return
        }
        let revision = UUID()
        drafts[draft.id]?.previewRevision = revision
        Task {
            let query = T3Action.previewDraft(
                id: draft.id, provider: draft.providerOverride, workspaceID: draft.workspaceID,
                settings: draft.settings, checkout: checkout(for: draft)
            )
            guard case .draft(let row) = try? await request(query),
                  unsentDraft(draft.id)?.previewRevision == revision else { return }
            drafts[draft.id]?.preview = row
        }
    }

    /// Picks the agent a draft's task is created with, until its first prompt is sent.
    func setProvider(_ provider: AgentProvider, ofDraft id: String) {
        updateDraft(id) { draft in
            guard draft.providerOverride?.id != provider.id else { return }
            draft.providerOverride = provider
            // A permission mode means the same with either agent; model settings don't.
            draft.settings = draft.settings?.permissionMode.map { TaskStartSettings(permissionMode: $0) }
        }
    }

    /// Forgets a draft another has opened in place of, unless its first
    /// prompt has been sent, which leaves nothing behind on the host.
    func closeDraft(_ id: String) {
        guard unsentDraft(id) != nil else { return }
        drafts[id] = nil
        conversations.release(id)
    }

    /// The task a draft has become, once the host created it.
    func resolvedTaskID(_ id: String) -> String {
        drafts[id]?.taskID ?? id
    }

    /// Bind the runtime's template immediately. Its projection for this project
    /// replaces it in place, followed by the live row after launch.
    func displayedTask(_ id: String) -> WireTask? {
        let resolved = resolvedTaskID(id)
        if let task = task(resolved) { return task }
        guard let draft = drafts[id] ?? drafts.values.first(where: { $0.taskID == resolved }) else { return nil }
        let project = workspace(draft.workspaceID)
        let catalog = providers(at: project?.path)
        let explicit = catalog.first { $0.id == draft.providerOverride?.id }
        let template = explicit?.draftTemplate ?? project?.defaultDraft ?? catalog.first?.draftTemplate
        guard var row = draft.preview ?? template else { return nil }
        if draft.providerOverride != nil, explicit?.isAvailable != true { row.actions = [] }
        row.id = resolved
        if row.workspaceID == nil, let project {
            row.workspaceID = project.id
            row.projectName = project.name
            row.path = project.path
            row.directory = project.directory
        }
        return row
    }

    /// Draft model choices belong only to this device until the first prompt.
    /// Never send a draft ID to the host as though it were an existing task.
    func performDraftRequest(_ request: T3Action) -> HostReply? {
        guard case .task(let id, let action) = request, TaskDraft.isDraftID(id) else { return nil }
        guard let draft = unsentDraft(id), let row = displayedTask(id), row.actions.contains(.selectModel) else {
            return .failed(message: "This new chat can’t be changed right now.")
        }
        var choices = draft.settings ?? TaskStartSettings()
        switch action {
        case .selectModel(let modelID, let effort):
            choices.model = modelID
            choices.reasoningEffort = effort
        case .setFastMode(let enabled):
            choices.isFastMode = enabled
        case .setPermissionMode(let mode):
            choices.permissionMode = mode
        default:
            return .failed(message: "This action needs an existing chat.")
        }
        updateDraft(id) {
            if choices.model != nil || choices.isFastMode != nil { $0.providerOverride = row.provider }
            $0.settings = choices
        }
        return .done
    }

    /// Has the host create a draft's task for its first prompt. Prompts sent
    /// meanwhile wait with it, and all fail together if the host can't.
    func createTask(from draft: TaskDraft) {
        guard let first = conversations.pendingPrompts[draft.id]?.first else { return }
        var creating = draft
        creating.isCreating = true
        drafts[creating.id] = creating
        // Leaving the app right after sending still starts the chat.
        let hold = BackgroundHold("Start Chat")
        Task {
            defer { hold.end() }
            do {
                let launch = T3Action.compose(
                    provider: draft.providerOverride, workspaceID: draft.workspaceID, settings: draft.settings,
                    checkout: checkout(for: draft), initial: first
                )
                guard case .task(let taskID) = try await request(launch, key: draft.key) else {
                    throw HostClientError.unexpectedReply
                }
                didCreateTask(taskID, from: draft.id, sent: first.id)
            } catch {
                guard var failed = drafts[draft.id] else { return }
                failed.isCreating = false
                drafts[failed.id] = failed
                actionError = error.localizedDescription
                previewDraft(failed)
                // The composer prepends each return to text entered since launch.
                let prompts = conversations.pendingPrompts[draft.id] ?? []
                conversations.pendingPrompts[draft.id] = nil
                for prompt in prompts.reversed() {
                    connections?.delegate?.host(self, didGiveBack: prompt, to: draft.id)
                }
            }
        }
    }

    /// T3 launched the thread with its first message. Only send follow-ups
    /// typed while the launch was in flight.
    private func didCreateTask(_ taskID: String, from draftID: String, sent: UUID) {
        guard var draft = drafts[draftID] else { return }
        draft.isCreating = false
        draft.taskID = taskID
        drafts[draft.id] = draft
        let moved = conversations.promoteDraft(draftID, to: taskID, shown: onPendingPromptShown)
        for prompt in moved where prompt.id != sent { deliver(prompt, to: taskID) }
        if !followsTranscript(taskID), connections?.delegate?.host(self, isShowingDraft: draftID) != true {
            conversations.release(taskID)
        }
        connections?.delegate?.host(self, didCreateTask: taskID, from: draft)
    }

    /// The repository a new task in a project can start in a new worktree of:
    /// the one whose main checkout is the project's primary folder.
    /// Nil until the host has sent the folder's status, which
    /// `.git(GitScope(workspaceID:))` follows.
    func startingRepository(in workspaceID: UUID) -> GitRepositoryStatus? {
        guard let workspace = workspace(workspaceID),
              let repository = gitStatuses[GitScope(workspaceID: workspaceID)]?.first(where: { $0.projectFolder == workspace.path }),
              repository.mainRepositoryURL.filePath == repository.repositoryRootURL.standardizedFileURL.filePath
        else { return nil }
        return repository
    }

    /// Drops drafts whose task the task list now shows, once they're off screen.
    func dropListedDrafts() {
        for (id, draft) in drafts {
            guard let taskID = draft.taskID, task(taskID) != nil,
                  connections?.delegate?.host(self, isShowingDraft: id) != true else { continue }
            drafts[id] = nil
            conversations.pages[id] = nil
        }
    }
}
