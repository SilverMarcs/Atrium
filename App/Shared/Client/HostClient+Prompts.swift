import Foundation

extension HostClient {
    // MARK: - Prompts

    /// T3 refreshes the workspace catalog and ranks matches. The unfiltered
    /// list supplies names for tinting skills in the editor.
    @discardableResult
    func listSkills(for task: WireTask, query: String = "") async throws -> [AgentSkill] {
        guard case .skills(let listed) = try await request(.skills(
            taskID: task.id, provider: task.provider, workspaceID: task.workspaceID, query: query
        )) else { throw HostClientError.unexpectedReply }
        try Task.checkCancellation()
        let scope = SkillScope(task)
        if query.isEmpty, listedSkills[scope] != listed { listedSkills[scope] = listed }
        return listed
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
    /// - Returns: The ID of the prompt's row in the timeline.
    @discardableResult
    func sendPrompt(_ text: String, images: [Data] = [], to taskID: String, prefersQueue: Bool = false) -> PendingPrompt.ID {
        // A key event can still reference the draft during the handoff frame.
        let taskID = resolvedTaskID(taskID)
        let prompt = PendingPrompt(text: text, images: images, prefersQueue: prefersQueue)
        conversations.enqueue(prompt, to: taskID)
        if let draft = drafts[taskID] {
            // Follow-ups wait for launch and are sent under the new thread ID.
            if !draft.isCreating { createTask(from: draft) }
        } else {
            deliver(prompt, to: taskID)
        }
        return prompt.id
    }

    func cancelQueued(_ runID: String, in taskID: String) {
        Task {
            do { _ = try await request(.task(id: taskID, action: .cancelQueued(runID: runID))) }
            catch { actionError = error.localizedDescription }
        }
    }

    /// Takes a draft out of a project's scratchpad, to put in a composer.
    /// - Returns: Its text and images as they were added.
    func takeScratchpadDraft(_ id: UUID, from workspaceID: UUID) async throws -> (text: String, images: [Data]) {
        guard case .queuedPrompt(let text, let images) = try await request(
            .workspace(id: workspaceID, action: .removeScratchpadDraft(id: id))
        ) else { throw HostClientError.unexpectedReply }
        return (text, images)
    }

    func interrupt(_ taskID: String) async throws {
        _ = try await request(.interrupt(taskID: taskID))
    }

    /// Keep a visible prompt until its T3 page arrives. Once the view has
    /// closed only a rejected send needs to return to the composer.
    func deliver(_ prompt: PendingPrompt, to taskID: String) {
        conversations.beganSending(prompt.id)
        let hold = BackgroundHold("Send Prompt")
        Task {
            defer { hold.end() }
            do {
                _ = try await request(.prompt(
                    taskID: taskID, text: prompt.text, images: prompt.images,
                    queue: prompt.prefersQueue ? prompt.id : nil
                ), key: prompt.id)
                conversations.finishedSending(prompt.id, in: taskID, keepBubble: followsTranscript(taskID))
            } catch {
                guard conversations.finishedSending(prompt.id, in: taskID, keepBubble: false) else { return }
                actionError = error.localizedDescription
                connections?.delegate?.host(self, didGiveBack: prompt, to: taskID)
            }
        }
    }
}

/// Mirrors T3's provider workspace snapshot key. Each HostClient already
/// belongs to one environment, so chats in one checkout share a catalog.
struct SkillScope: Hashable {
    let instanceID: String
    let directory: String

    init(_ task: WireTask) {
        instanceID = task.provider.instanceId
        directory = task.path
    }
}
