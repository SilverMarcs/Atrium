import Foundation

extension HostClient {
    // MARK: - Prompts

    /// Asks the host which skills `task`'s agent can use, for `skills(for:)`.
    func listSkills(for task: WireTask) async throws {
        guard case .skills(let listed) = try await request(.skills(taskID: task.id, provider: task.provider, workspaceID: task.workspaceID)) else {
            throw HostClientError.unexpectedReply
        }
        let scope = SkillScope(task)
        if listedSkills[scope] != listed { listedSkills[scope] = listed }
    }

    /// The skills `task`'s agent can use, as last listed.
    func skills(for task: WireTask) -> [AgentSkill] {
        listedSkills[SkillScope(task)] ?? []
    }

    /// The names of the skills `task`'s agent can use, as last listed.
    func skillNames(for task: WireTask) -> Set<String> {
        Set(skills(for: task).map(\.name))
    }

    /// Sends a prompt to a task's agent, showing it in the timeline at once.
    /// One that needs work first, such as transcribing or uploading, shows
    /// as it's prepared and goes with `finishPreparing`. Prompts reach the
    /// agent in the order they were sent. One the host doesn't take stays
    /// there, saying why, to be sent again.
    /// - Returns: The ID of the prompt's row in the timeline.
    @discardableResult
    func sendPrompt(
        _ text: String, images: [Data] = [], to taskID: String, id: UUID = UUID(),
        preparing: PendingPrompt.Preparation? = nil, replacing replacedMessageID: String? = nil
    ) -> PendingPrompt.ID {
        let status = displayedTask(taskID)?.status
        let prompt = conversations.enqueue(
            text, images: images, to: taskID, id: id, preparing: preparing ?? .waiting, replacing: replacedMessageID,
            isSteer: status?.isWorking == true)
        sendReadyPrompts(in: taskID)
        return prompt.id
    }

    /// A prompt shown while it was prepared takes its final text and images,
    /// and goes once the prompts before it have. One sent to a draft is found
    /// in the task the host has created for it since.
    func finishPreparing(_ id: PendingPrompt.ID, text: String, images: [Data], in taskID: String) {
        let taskID = resolvedTaskID(taskID)
        conversations.finishPreparing(id, text: text, images: images, in: taskID)
        sendReadyPrompts(in: taskID)
    }

    /// Takes out a prompt that couldn't be prepared; those after it go on.
    func cancelPreparing(_ id: PendingPrompt.ID, in taskID: String) {
        let taskID = resolvedTaskID(taskID)
        conversations.cancelPreparing(id, in: taskID)
        sendReadyPrompts(in: taskID)
    }

    /// Sends again a prompt the host didn't take, after any sent since.
    func retryPrompt(_ id: PendingPrompt.ID, in taskID: String) {
        conversations.retry(id, in: taskID)
        sendReadyPrompts(in: taskID)
    }

    private func sendReadyPrompts(in taskID: String) {
        for id in conversations.startReady(in: taskID, status: displayedTask(taskID)?.status) {
            deliver(id, to: taskID)
        }
    }

    /// Shows a prompt waiting for the agent's turn to end at once, after any
    /// already waiting, until `queuePrompt` has the host take it.
    func showQueueing(
        _ text: String, images: [Data], to taskID: String, preparing: PendingPrompt.Preparation = .waiting
    ) -> PendingPrompt.ID {
        let prompt = PendingPrompt(text: text, images: images, state: .preparing(preparing))
        conversations.queueing[taskID, default: []].append(prompt)
        return prompt.id
    }

    /// Has the host queue a prompt shown with `showQueueing`. It joins any
    /// prompt already waiting; one that starts waiting keeps its ID.
    func queuePrompt(_ id: PendingPrompt.ID, text: String, images: [Data], to taskID: String) async throws {
        conversations.updateQueueing(id, in: taskID) {
            $0.text = text
            $0.images = images
            $0.state = .sending
        }
        _ = try await request(.prompt(taskID: taskID, text: text, images: images, queue: id))
    }

    /// The prompt waiting for the agent's turn to end, with what this device
    /// is adding to it.
    func waitingPrompt(of task: WireTask) -> WaitingPrompt? {
        conversations.waitingPrompt(in: task.id, listed: task.queuedPrompt)
    }

    /// Has the host save files attached to a prompt, for its agent to read.
    /// A host from before attachments says it needs an update.
    /// - Returns: Where it saved each, in order.
    func savePromptFiles(_ files: [PromptFile]) async throws -> [String] {
        guard case .promptFiles(let paths) = try await request(.savePromptFiles(files)), paths.count == files.count else {
            throw HostClientError.unexpectedReply
        }
        return paths
    }

    /// Takes back the prompt waiting for the agent's turn to end, to edit it.
    /// - Returns: Its text and images as they were sent.
    func takeQueuedPrompt(from taskID: String) async throws -> (text: String, images: [Data]) {
        guard case .queuedPrompt(let text, let images) = try await request(.task(id: taskID, action: .takeQueuedPrompt)) else {
            throw HostClientError.unexpectedReply
        }
        return (text, images)
    }

    /// Takes a draft out of a project's scratchpad, to put in a composer.
    /// - Returns: Its text and images as they were added.
    func takeScratchpadDraft(_ id: UUID, from workspaceID: UUID) async throws -> (text: String, images: [Data]) {
        guard case .queuedPrompt(let text, let images) = try await request(
            .workspace(id: workspaceID, action: .removeScratchpadDraft(id: id))
        ) else { throw HostClientError.unexpectedReply }
        return (text, images)
    }

    /// Stops the agent's turn.
    /// - Returns: The prompt that was queued behind the turn, for the
    ///   composer, with its images as they were sent.
    func interrupt(_ taskID: String) async throws -> (text: String, images: [Data])? {
        guard case .queuedPrompt(let text, let images) = try await request(.interrupt(taskID: taskID)) else { return nil }
        return (text, images)
    }

    /// Sends a prompt to a task's agent and returns once the host has handed it
    /// over. Sending again with the same key, after the reply was lost,
    /// returns the first result instead of prompting the agent again.
    func submitPrompt(_ text: String, images: [Data] = [], to taskID: String, key: UUID) async throws {
        _ = try await request(.prompt(taskID: taskID, text: text, images: images), key: key)
    }

    /// Has the host create a task in one of its projects, ready for its first
    /// prompt. Asking again with the same key returns the same task.
    func createTask(
        provider: AgentProvider, workspaceID: UUID, settings: TaskStartSettings? = nil,
        checkout: TaskStartCheckout? = nil, worktreePrompt: String? = nil, key: UUID
    ) async throws -> String {
        guard case .task(let taskID) = try await request(
            .compose(provider: provider, workspaceID: workspaceID, settings: settings, checkout: checkout,
                     worktreePrompt: worktreePrompt), key: key
        ) else {
            throw HostClientError.unexpectedReply
        }
        return taskID
    }

    /// Removes a prompt and the conversation after it, keeping files as they
    /// are, so an edited prompt can replace it.
    /// - Returns: The removed prompt's images, to send with its replacement.
    func rewind(_ taskID: String, before messageTarget: String) async throws -> [Data] {
        switch try await request(.task(id: taskID, action: .rewind(messageID: messageTarget))) {
        case .transcriptRewound(let images):
            return images
        case .rewound(let messages, let images):
            applyLegacyTranscript(messages, in: taskID)
            return images
        default:
            throw HostClientError.unexpectedReply
        }
    }

    func deliver(_ id: UUID, to taskID: String) {
        guard conversations.pendingPrompts[taskID]?.contains(where: { $0.id == id }) == true else { return }
        conversations.tasksAwaitingAgent[taskID] = id
        // A draft's prompts wait for the host to create its task.
        if let draft = drafts[taskID] {
            if !draft.isCreating, draft.taskID == nil { createTask(from: draft) }
            return
        }
        conversations.deliver(id, to: taskID) { prompt in
            try await self.submitPrompt(prompt.text, images: prompt.images, to: taskID, key: prompt.id)
        } status: { [weak self] in
            self?.task(taskID)?.status
        }
    }
}

/// What a task's skills depend on: a new chat keeps its ID while its
/// provider or project changes.
struct SkillScope: Hashable {
    let taskID: String
    let provider: AgentProvider
    let workspaceID: UUID?

    init(_ task: WireTask) {
        taskID = task.id
        provider = task.provider
        workspaceID = task.workspaceID
    }
}
