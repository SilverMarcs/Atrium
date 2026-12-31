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
    /// A failed send stays there with a retry button instead of an alert.
    /// - Returns: The ID of the prompt's row in the timeline.
    @discardableResult
    func sendPrompt(_ text: String, images: [Data] = [], to taskID: String) -> PendingPrompt.ID {
        let status = task(taskID)?.status
        let prompt = conversations.enqueue(text, images: images, to: taskID, isSteer: status == .processing || status == .waiting)
        deliver(prompt.id, to: taskID)
        return prompt.id
    }

    /// Has a prompt wait for the agent's current turn to end, added to any
    /// prompt already waiting. The task shows it waiting at once.
    func queuePrompt(_ text: String, images: [Data] = [], to taskID: String) async throws {
        let id = task(taskID)?.queuedPrompt?.id ?? UUID()
        _ = try await request(.prompt(taskID: taskID, text: text, images: images, queue: id))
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
