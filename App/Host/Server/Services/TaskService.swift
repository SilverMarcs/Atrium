import Foundation

/// Performs task actions for clients through the controllers that own tasks,
/// so every client follows identical rules.
@MainActor
struct TaskService {
    let integrations: AgentIntegrationStore
    let sessions: TaskSessionController
    let workspaces: WorkspaceStore
    let queue: PromptQueue
    let orchestrator: Orchestrator

    /// A person may take back only a person's queued prompt, and an agent only
    /// one it queued from `caller`, its session, as with `interrupt`.
    func perform(_ action: TaskAction, onTask id: String, byPerson isPerson: Bool, caller: String?) async -> HostReply {
        guard let thread = integrations.thread(id) else { return .failed(message: "This task no longer exists.") }
        return await reportingErrors {
            switch action {
            case .rewind(let messageID):
                do {
                    let result = try await integrations.rewind(thread, before: messageID)
                    return .rewound(messages: result.messages.foldingReports(), images: result.images)
                } catch { return .failed(message: error.localizedDescription) }
            case .takeQueuedPrompt:
                guard let waiting = queue.entries[id] else { return .failed(message: "This message has already been sent.") }
                guard isPerson ? waiting.requester == nil : waiting.requester != nil && waiting.requester == caller else {
                    return .failed(message: waiting.requester == nil
                        ? "The user queued this message, so only they can change it."
                        : "Another session queued this message, so only it can change it.")
                }
                guard queue.take(from: id) != nil else { return .failed(message: "This message is already being sent.") }
                return .queuedPrompt(text: waiting.text, images: waiting.images)
            case .respond(let interactionID, let decision):
                guard let request = integrations.interactions.first(where: { $0.id == interactionID && $0.taskID == id }) else {
                    return .failed(message: "This request has already been answered or cancelled.")
                }
                do { try await integrations.respond(to: request, with: decision) }
                catch { return .failed(message: error.localizedDescription) }
            case .settle:
                sessions.settle(thread)
            case .restore:
                sessions.restore(thread)
            case .snooze(let date):
                sessions.snooze(thread, until: date)
            case .unsnooze:
                sessions.unsnooze(thread)
            case .viewed:
                integrations.acknowledgeResult(for: thread.id)
            case .markRead:
                await integrations.markRead(thread)
            case .markUnread:
                await integrations.markUnread(thread)
            case .rename(let title):
                await integrations.renameThread(thread, to: title)
            case .fork(let provider, let messageID):
                if let forked = await sessions.fork(thread, into: provider, before: messageID) {
                    return .forked(taskID: forked.fork.id, images: forked.images)
                }
            case .startSideChat:
                if let sideChat = await sessions.startSideChat(of: thread) { return .task(id: sideChat.id) }
            case .delete:
                await sessions.delete(thread)
            case .openTerminal:
                do { try await sessions.openTerminal(for: thread) }
                catch { return .failed(message: error.localizedDescription) }
            case .selectModel(let model, let reasoningEffort):
                return await changeSettings(.model(model, reasoningEffort: reasoningEffort), of: thread)
            case .setFastMode(let isOn):
                return await changeSettings(.fastMode(isOn), of: thread)
            case .setPermissionMode(let mode):
                return await changeSettings(.permissionMode(mode), of: thread)
            case .stopBackgroundSession(let sessionID):
                do { try await integrations.stopBackgroundSession(id: sessionID, of: thread.id) }
                catch { return .failed(message: error.localizedDescription) }
            }
            return .done
        }
    }

    /// Sends a prompt to the task's agent, or with `queueID`, queues it while the
    /// agent works. A prompt from another session's agent goes through the
    /// orchestrator, which reports the turn back to that session.
    func prompt(_ text: String, images: [Data], toTask id: String, queueID: UUID? = nil, from caller: String? = nil, ceiling: PermissionMode? = nil) async -> HostReply {
        if let caller {
            return await orchestrator.delegate(text, images: images, to: id, from: caller, queueID: queueID, ceiling: ceiling, using: self)
        }
        return await send(text, images: images, toTask: id, queueID: queueID, ceiling: ceiling)
    }

    /// Stops the task's turn, and everything working for it. The prompt queued
    /// behind the turn doesn't start the next one: a person gets their own back
    /// for the composer, and an agent that queued one hears it wasn't sent. An
    /// agent's stop takes only its own.
    func interrupt(_ id: String, byPerson isPerson: Bool, caller: String?) async -> HostReply {
        guard let thread = integrations.thread(id) else { return .failed(message: "This task no longer exists.") }
        let waiting = queue.entries[id]
        let queued = isPerson || (waiting?.requester != nil && waiting?.requester == caller)
            ? queue.take(from: id) : nil
        do {
            try await orchestrator.stop(thread)
            guard let queued else { return .done }
            if let requester = queued.requester {
                if isPerson { orchestrator.queuedPromptDropped(for: id, from: requester) }
                return .done
            }
            return .queuedPrompt(text: queued.text, images: queued.images)
        } catch {
            if let queued { queue.putBack(queued, to: id) }
            return .failed(message: error.localizedDescription)
        }
    }

    /// Sends a prompt as its sender wrote it, or queues it; `prompt` decides who sends.
    func send(_ text: String, images: [Data], toTask id: String, queueID: UUID? = nil, ceiling: PermissionMode? = nil) async -> HostReply {
        guard let thread = integrations.thread(id) else { return .failed(message: "This task no longer exists.") }
        if let queueID, thread.status.isWorking {
            if queue.entries[id]?.requiresReview == true {
                return .failed(message: "Check the previous message’s delivery before queuing another.")
            }
            guard queue.add(text, images: images, to: id, as: queueID, ceiling: ceiling) else {
                return .failed(message: "Another session’s message is waiting for this turn to end. Send yours once it has gone.")
            }
            integrations.resurface(thread)
            return .done
        }
        do {
            let imageURLs = try PromptAttachments.save(images)
            try await integrations.sendPrompt(text, images: imageURLs, to: thread)
            // A successful prompt wakes the task even before its provider reports
            // the new turn, matching the client's optimistic move.
            integrations.resurface(thread)
            return .done
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }

    func skills(forTask id: String, provider: AgentProvider, workspaceID: UUID?) async -> HostReply {
        do {
            if let thread = integrations.thread(id) {
                return .skills(try await integrations.skills(for: thread))
            }
            guard let workspaceID, let workspace = workspaces.workspaces.first(where: { $0.id == workspaceID }) else {
                return .failed(message: "This task or project no longer exists.")
            }
            return .skills(try await integrations.skills(provider: provider, directory: workspace.directory))
        } catch { return .failed(message: error.localizedDescription) }
    }

    private func changeSettings(_ change: AgentSettingsChange, of thread: AgentThread) async -> HostReply {
        do {
            try await sessions.changeSettings(change, of: thread)
            return .done
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }

    func compose(provider: AgentProvider, workspaceID: UUID, settings: TaskStartSettings? = nil,
                 checkout: TaskStartCheckout? = nil, worktreePrompt: String? = nil) async -> HostReply {
        guard integrations.availableProviders.contains(provider) else {
            return .failed(message: "That agent isn’t enabled on this host.")
        }
        guard let workspace = workspaces.workspaces.first(where: { $0.id == workspaceID }) else {
            return .failed(message: "That project is no longer on this host.")
        }
        guard !sessions.isOpening else {
            return .failed(message: "This host is still opening another task.")
        }
        return await reportingErrors {
            guard let thread = await sessions.compose(provider: provider, workspace: workspace, settings: settings,
                                                      checkout: checkout, worktreePrompt: worktreePrompt) else {
                return .failed(message: "Couldn’t start a task.")
            }
            return .task(id: thread.id)
        }
    }

    /// The controllers report failures as the integration store's action error.
    /// A failure is returned to the client that caused it instead.
    private func reportingErrors(_ operation: () async -> HostReply) async -> HostReply {
        let previous = integrations.actionError
        let reply = await operation()
        guard let error = integrations.actionError, error != previous else { return reply }
        integrations.actionError = previous
        return .failed(message: error)
    }
}
