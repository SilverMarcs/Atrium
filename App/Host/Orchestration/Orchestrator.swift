import Foundation

/// Lets sessions hand work to each other through Diffs’ session tools, and
/// brings each one's result back to the session that asked.
///
/// Two links are kept apart. Who a session belongs to is settled when it's
/// started: one an agent on this Mac starts with `start_session` is listed under the
/// agent's session, alerts as it and stops with it, unless it's started
/// standalone. Who a turn reports to is settled by each prompt: when an
/// agent prompts any session, its prompt is relayed, marked as the other
/// agent's, and that turn reports back to it, wherever the session is listed.
/// The caller ends its turn instead of waiting. Once every turn it asked for
/// is done, their final replies go to it together as a new prompt, once it's
/// free, so a caller that handed out several pieces of work wakes once for
/// them. Questions the delegated agents ask go up as soon as they're asked.
///
/// A delegated turn is done once its session is: its turn is over and
/// nothing it started is still going that would wake it again, such as work
/// it handed on in turn or a subagent of its own.
///
/// A session that finishes alerts the user once it's done in the same
/// sense, so the alert comes after the turn that reads its subagents' and
/// helpers' results, not before they're back.
///
/// Stopping a session stops every session that belongs to it, and nothing
/// reports back to anything stopped.
@MainActor
final class Orchestrator {
    /// How long a session must stay done for its turn to end, and for it to
    /// alert or settle. An agent can start its next turn right after one
    /// ends, as Claude does when a background subagent reports back.
    private static let settleDelay: Duration = .seconds(2)
    /// The longest result sent inline; `read_session` has the rest.
    private static let resultLength = 12_000

    private let integrations: AgentIntegrationStore
    private let store: OrchestrationStore
    private var flushing: Set<String> = []
    private var isSettleScheduled = false
    /// Sessions prompted that haven't been seen working since, whose turn is still to come.
    private var prompted: Set<String> = []
    /// Sessions whose first status since launch has been seen, to follow turns left running.
    private var observedSessions: Set<String> = []
    /// Sessions whose own agent asked to settle them, which settle once they're done.
    private var settlingThemselves: Set<String> = []
    /// Sessions that finished a turn, which alert once they're done.
    private var finishing: Set<String> = []
    /// Sessions waiting out the moment they must stay done.
    private var staying: Set<String> = []
    /// Alerts the user about a session that finished or needs input.
    var onAlert: ((AgentThread) -> Void)?
    /// Settles a session whose agent asked for it, once its turn is over.
    var onSettleItself: ((AgentThread) -> Void)?

    init(integrations: AgentIntegrationStore, directory: URL) {
        self.integrations = integrations
        store = OrchestrationStore(file: directory.appending(path: "orchestration.json"))
        // Whether a prompt sent before Diffs quit reached its agent can't be
        // known; its turn counts as begun, and ends when the session is done.
        for (id, turn) in store.turns where turn.state == .sent { store.turns[id]?.state = .running }
    }

    // MARK: - Reading

    /// The local session or paired device that started this session.
    func origin(of thread: AgentThread) -> WireTaskOrigin? {
        if let parent = store.parents[thread.id] { return .session(parent) }
        return store.devices[thread.id].map(WireTaskOrigin.device)
    }

    /// The session a thread belongs to: one whose agent started it, or runs it.
    private func parentID(of thread: AgentThread) -> String? {
        store.parents[thread.id] ?? thread.parentID
    }

    /// The session to alert the user about when a session finishes or needs
    /// input. Sessions working for another are listed under it, so they alert
    /// as it, and only when they need an answer: their result goes to that
    /// session anyway. Sessions a paired agent started likewise alert
    /// only when they need one, as that client reports the rest.
    private func attentionTarget(for thread: AgentThread) -> AgentThread? {
        var target = thread
        var visited: Set<String> = [thread.id]
        while let id = parentID(of: target), let parent = self.integrations.thread(id), visited.insert(id).inserted {
            target = parent
        }
        guard target.id != thread.id || store.devices[thread.id] != nil else { return thread }
        guard thread.status == .waiting else { return nil }
        target.status = .waiting
        return target
    }

    /// Sessions with work still going below them, which a stop would end.
    func sessionsWithWorkingDescendants() -> Set<String> {
        var ids: Set<String> = []
        var pending = integrations.threads.filter(\.status.isWorking).map(\.id)
        while let id = pending.popLast() {
            for above in stoppers(of: id) where ids.insert(above).inserted {
                pending.append(above)
            }
        }
        return ids
    }

    // MARK: - Starting work

    /// The session a tool call comes from, when it's working, as an agent is
    /// while it calls a tool. A subagent works for its session, which counts as the caller.
    func caller(for id: String) async -> String? {
        guard let thread = await integrations.lookUpThread(id) else { return nil }
        var session = thread
        if let parentID = thread.parentID, let parent = await integrations.lookUpThread(parentID) { session = parent }
        return thread.status.isWorking || session.status.isWorking ? session.id : nil
    }

    /// Records the local caller or paired agent that started a session.
    func started(_ id: String, by device: ClientDevice, caller: String?) {
        if let caller { store.parents[id] = caller } else { store.devices[id] = device.name }
    }

    /// Relays a prompt from the caller's agent to a session, whose turn then
    /// reports back to the caller. Where the session is listed stays as it was.
    /// With `queueID`, a prompt to a session that's working waits for its turn
    /// to end, and is relayed then.
    func delegate(
        _ text: String, images: [Data], to id: String, from callerID: String, queueID: UUID? = nil, ceiling: PermissionMode? = nil, using tasks: TaskService
    ) async -> HostReply {
        guard self.integrations.thread(id) != nil, let caller = self.integrations.thread(callerID) else { return .failed(message: "That session no longer exists.") }
        guard id != callerID, !requesters(of: callerID).contains(id) else {
            return .failed(message: "That session handed you this work. End your turn with your result instead: Diffs sends it back.")
        }
        // A prompt joins a turn still under way; a finished one not yet sent back is superseded by the next.
        // Another session's turn is left to finish and reach it first.
        let previous = store.turns[id]
        if let previous, previous.requester != callerID {
            return .failed(message: """
                That session is still on a turn another session asked for. Try again once its result has gone back, \
                or read it with `read_session`.
                """)
        }
        // Its turn starts, and reports back, once the queue sends it.
        if let queueID, self.integrations.thread(id)?.status.isWorking == true {
            if tasks.queue.entries[id]?.requiresReview == true {
                return .failed(message: "Check delivery of the previous message before queuing another.")
            }
            guard tasks.queue.add(text, images: images, to: id, as: queueID, from: callerID, ceiling: ceiling) else {
                return .failed(message: """
                    That session already has a message from someone else waiting for its turn to end. Set `steer` to true to \
                    join its current turn instead, or send yours once that message has gone.
                    """)
            }
            return .done
        }
        if previous == nil || previous?.state == .finished { store.turns[id] = DelegatedTurn(requester: callerID) }
        prompted.insert(id)
        let reply = await tasks.send(RelayedMessage.task(text, from: name(of: caller)), images: images, toTask: id)
        if case .failed = reply {
            prompted.remove(id)
            store.turns[id] = previous
        } else if let latest = self.integrations.thread(id) {
            // The turn may have begun before the prompt call returned, or the prompt joined one under way.
            observe(latest)
        }
        return reply
    }

    /// A person stopped a session before the prompt an agent queued for it
    /// went, so it won't: the agent hears so, as that turn's result.
    func queuedPromptDropped(for id: String, from requesterID: String) {
        // A turn it asked for, which reports the stop itself, keeps its place.
        guard store.turns[id] == nil, integrations.thread(requesterID) != nil else { return }
        store.turns[id] = DelegatedTurn(
            requester: requesterID, state: .finished, outcome: .stopped,
            result: "The user stopped this session's turn before your queued message reached it, so it wasn't sent.")
        settleSoon()
    }

    /// The sessions waiting on a session's turn under way, nearest first: the
    /// one that asked for it, the one that asked for that one's, and so on.
    private func requesters(of id: String) -> [String] {
        var ids: [String] = []
        var current = id
        while let turn = store.turns[current], turn.state != .finished, turn.requester != id, !ids.contains(turn.requester) {
            ids.append(turn.requester)
            current = turn.requester
        }
        return ids
    }

    // MARK: - Following sessions

    /// A session finished or needs input. A question alerts at once, and a
    /// finished turn once its session is done.
    func attention(_ thread: AgentThread) {
        guard let target = attentionTarget(for: thread) else { return }
        if target.status == .waiting {
            // Once the store holds the session as it is now.
            if integrations.asideThreadIDs.contains(target.id) { Task { integrations.resurface(target) } }
            onAlert?(target)
        } else {
            finishing.insert(target.id)
            settleSoon()
        }
    }

    /// Called with every status a session reports, in order.
    func observe(_ thread: AgentThread) {
        if observedSessions.insert(thread.id).inserted, store.turns[thread.id] != nil {
            // A turn left running when Diffs quit is followed again, with the
            // conversation open so its events reach Diffs.
            Task { try? await integrations.openConversation(thread) }
        }
        if thread.status.isWorking {
            prompted.remove(thread.id)
            if store.turns[thread.id]?.state == .sent { store.turns[thread.id]?.state = .running }
        }
        settleSoon()
    }

    /// Sends a session updates from outside any session, with whatever else
    /// waits for it, once it's free. A settled or snoozed session is taken
    /// back up, unless every update is routine: then it stays where it is
    /// while its agent works, and comes back only for a question or a failure.
    func notify(_ id: String, _ items: [RelayedMessage.Item]) {
        store.updates[id, default: []] += items
        settleSoon()
    }

    /// The session is gone: nothing reports to it or from it anymore.
    func sessionRemoved(_ id: String) {
        settlingThemselves.remove(id)
        store.updates[id] = nil
        finishing.remove(id)
        store.turns[id] = nil
        store.parents[id] = nil
        store.devices[id] = nil
        for (child, parent) in store.parents where parent == id {
            store.parents[child] = nil
        }
        for (other, turn) in store.turns where turn.requester == id {
            store.turns[other] = nil
        }
    }

    // MARK: - Settling

    /// A session's own agent asked to settle it. Settling at once would stop
    /// the agent before it finishes its reply, and what the request leaves
    /// behind, such as Claude reporting the finished command, would start a
    /// turn that takes the session back up. So it settles once it's done.
    func settleWhenDone(_ id: String) {
        settlingThemselves.insert(id)
        settleSoon()
    }

    /// Someone else prompted, settled or restored the session, which overrides its own request.
    func cancelSettling(_ id: String) {
        settlingThemselves.remove(id)
    }

    /// Once a session has stayed done a moment, alerts about it if it
    /// finished a turn, ends the turn another session asked of it, settles
    /// it if it asked to, and ends its work aside.
    private func stayedDone(_ id: String) async {
        guard staying.insert(id).inserted else { return }
        defer { staying.remove(id) }
        try? await Task.sleep(for: Self.settleDelay)
        // The session may have moved on meanwhile; it's handled when it's done again.
        guard let thread = self.integrations.thread(id), isDone(thread) else { return }
        if finishing.remove(id) != nil, thread.status == .done, integrations.alertsAbout(id) {
            onAlert?(thread)
        }
        if store.turns[id]?.state == .running { await complete(thread) }
        // Reading the turn's reply took a moment, which the session may have moved on in.
        if settlingThemselves.contains(id), let latest = self.integrations.thread(id), isDone(latest) {
            settlingThemselves.remove(id)
            onSettleItself?(latest)
        }
        // A command left in the background can wake the agent again, and ends with a settled session.
        if integrations.asideThreadIDs.contains(id), let latest = self.integrations.thread(id), isDone(latest) {
            if latest.status == .failed {
                integrations.resurface(latest)
            } else if !integrations.backgroundSessions.contains(where: { $0.taskID == id }) {
                integrations.finishAside(latest)
            }
        }
    }

    /// Settles after any change to a session's status or background commands,
    /// once the change is through and every session's status reads as reported.
    func settleSoon() {
        guard !isSettleScheduled else { return }
        isSettleScheduled = true
        Task {
            isSettleScheduled = false
            settle()
        }
    }

    /// Follows up on the sessions that are done, and sends what's ready to
    /// the sessions that asked.
    private func settle() {
        let running = store.turns.filter { $0.value.state == .running }.keys
        for id in settlingThemselves.union(finishing).union(running).union(integrations.asideThreadIDs) {
            if let thread = self.integrations.thread(id), isDone(thread) { Task { await stayedDone(id) } }
        }
        let ready = store.turns.filter { $0.value.state == .finished || !newQuestions(from: $0.key).isEmpty }
        for requester in Set(ready.values.map(\.requester)).union(store.updates.keys) {
            Task { await flush(to: requester) }
        }
    }

    /// Whether a session has finished its turn with nothing it started still
    /// going that would wake it: work it handed on, a result on its way to
    /// it, or a subagent of its own.
    private func isDone(_ thread: AgentThread) -> Bool {
        guard Self.outcome(of: thread.status) != nil, !prompted.contains(thread.id) else { return false }
        let awaitsWork = store.turns.values.contains { $0.requester == thread.id }
        let hasWorkingSubagents = descendants(of: thread.id).contains { $0.isSubagent && $0.status.isWorking }
        return !awaitsWork && !hasWorkingSubagents
    }

    /// How a turn ends when its session is done in this status, or nil while it isn't.
    private static func outcome(of status: AgentThreadStatus) -> AgentThreadStatus? {
        switch status {
        case .done, .idle: .done
        case .failed, .stopped: status
        case .processing, .waiting, .unknown: nil
        }
    }

    /// Ends a turn with its session's final reply.
    private func complete(_ thread: AgentThread) async {
        let id = thread.id
        let messages = (try? await integrations.recentMessages(for: thread)) ?? []
        // The session may have moved on meanwhile; its turn ends when it's done again.
        guard store.turns[id]?.state == .running, let latest = self.integrations.thread(id), isDone(latest),
              let outcome = Self.outcome(of: latest.status) else { return }
        let prompt = messages.lastIndex { $0.role == .user && $0.relay?.kind != .results }
        let reply = Self.finalReply(Array(messages[(prompt.map { $0 + 1 } ?? 0)...]))
        store.turns[id]?.state = .finished
        store.turns[id]?.outcome = outcome
        store.turns[id]?.result = switch outcome {
        case .stopped: "The turn was stopped before it finished." + (reply.map { " Its last reply:\n\n" + $0 } ?? "")
        case .failed: reply ?? "The agent's turn failed."
        default: reply ?? "The agent finished without a reply."
        }
        settleSoon()
    }

    /// Everything the agent wrote in the turn, as the chat shows its reply.
    private static func finalReply(_ messages: [TranscriptMessage]) -> String? {
        let text = messages.filter { $0.role == .assistant }.flatMap(\.blocks).compactMap(\.text).joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }

    /// Questions a delegated agent waits on that the session that asked hasn't had yet.
    private func newQuestions(from id: String) -> [AgentInteraction] {
        let asked = store.turns[id]?.askedIDs ?? []
        // A secret is the user's to give, never another agent's.
        return integrations.interactions.filter {
            $0.taskID == id && !$0.questions.isEmpty && !asked.contains($0.id) && !SecretRequests.isRequest($0.id)
        }
    }

    // MARK: - Reporting back

    /// Sends every new question for a session, and every result once all the
    /// turns it asked for are done, in one prompt, once the session is free.
    /// They're marked sent first, so none goes twice, and put back if sending fails.
    private func flush(to requesterID: String) async {
        guard flushing.insert(requesterID).inserted else { return }
        defer { flushing.remove(requesterID) }
        // A watch can outlive the provider's recent history page. Keep the
        // recipient in the list until its provider lists the resumed turn.
        if store.updates[requesterID] != nil, integrations.thread(requesterID) == nil,
           let recipient = await integrations.lookUpThread(requesterID), store.updates[requesterID] != nil {
            integrations.registerDraft(recipient)
        }
        guard let requester = integrations.thread(requesterID), !requester.status.isWorking else { return }
        let asked = store.turns.filter { $0.value.requester == requesterID }.keys.sorted()
        // A settled session is done with: its results aren't sent, unless an update wakes it or it's working aside.
        let worksAside = integrations.asideThreadIDs.contains(requesterID)
        if integrations.settledThreadIDs.contains(requesterID), !worksAside, store.updates[requesterID] == nil {
            for id in asked where store.turns[id]?.state == .finished { store.turns[id] = nil }
            return
        }
        // Results wait until every turn it asked for is done, so they arrive
        // in one message; questions go at once, as an agent waits on them.
        let holdsResults = asked.contains { store.turns[$0]?.state != .finished }
        var sent: [String: DelegatedTurn] = [:]
        var items: [RelayedMessage.Item] = []
        for id in asked {
            guard let turn = store.turns[id], let child = self.integrations.thread(id) else { continue }
            let questions = newQuestions(from: id)
            if turn.state == .finished {
                guard !holdsResults else { continue }
                var text = turn.result ?? ""
                if text.count > Self.resultLength {
                    text = String(text.suffix(Self.resultLength)) + "\n\n(Shortened: `read_session` with session \(id) has all of it.)"
                }
                items.append(.init(sessionID: id, agent: name(of: child), text: text, outcome: turn.outcome))
            } else if !questions.isEmpty {
                items.append(.init(sessionID: id, agent: name(of: child), text: RelayedMessage.questions(questions, in: id), outcome: nil))
            } else { continue }
            sent[id] = turn
            if turn.state == .finished { store.turns[id] = nil } else { store.turns[id]?.askedIDs.formUnion(questions.map(\.id)) }
        }
        let pendingUpdates = store.updates.removeValue(forKey: requesterID) ?? []
        items += pendingUpdates
        guard !items.isEmpty else { return }
        let staysAside = !integrations.alertsAbout(requesterID) && (worksAside || !pendingUpdates.isEmpty)
            && pendingUpdates.allSatisfy { $0.isRoutine == true }
        prompted.insert(requesterID)
        do {
            try await integrations.sendPrompt(RelayedMessage.results(items, aside: staysAside ? requesterID : nil), to: requester, aside: staysAside)
            if !staysAside { integrations.resurface(requester) }
            if let latest = self.integrations.thread(requesterID) { observe(latest) }
        } catch {
            prompted.remove(requesterID)
            if !pendingUpdates.isEmpty, self.integrations.thread(requesterID) != nil {
                store.updates[requesterID] = pendingUpdates + (store.updates[requesterID] ?? [])
            }
            // Put back unless the session or the requester went meanwhile, or another turn took its place.
            for (id, turn) in sent where self.integrations.thread(id) != nil && self.integrations.thread(requesterID) != nil
                && (store.turns[id].map { $0.requester == requesterID } ?? true) {
                store.turns[id] = turn
            }
        }
    }

    // MARK: - Stopping

    /// Stops a session's turn and everything working for it, at every level,
    /// as the stop button does, with what they left running in the
    /// background: the sessions that belong to it, and the turns they asked
    /// of other sessions, which stay where they're listed. Nothing reports
    /// back to anything stopped, so a stop never wakes anyone.
    func stop(_ thread: AgentThread) async throws {
        // The session stops first: one that can't carries on as it was.
        if thread.status.isWorking {
            try await integrations.interrupt(thread)
        } else if thread.provider == .claude, thread.status == .failed, !thread.isSubagent {
            // A failed Claude turn (e.g. login expired) can leave shells in its worker.
            try await integrations.endBackgroundWork(thread)
        }
        store.turns[thread.id] = nil
        var stopped: Set<String> = [thread.id]
        for below in descendants(of: thread.id) {
            stopped.insert(below.id)
            let wasDelegated = store.turns.removeValue(forKey: below.id) != nil
            guard below.status.isWorking || wasDelegated else { continue }
            if below.status.isWorking { try? await integrations.interrupt(below) }
            try? await integrations.endBackgroundWork(below)
        }
        for (id, turn) in store.turns where stopped.contains(turn.requester) {
            store.turns[id] = nil
            if turn.state != .finished, let asked = self.integrations.thread(id) { try? await stop(asked) }
        }
    }

    /// The sessions whose stop stops this one: the one it belongs to, and
    /// the one its turn under way is for.
    private func stoppers(of id: String) -> [String] {
        var ids: [String] = []
        if let thread = self.integrations.thread(id), let parent = parentID(of: thread) { ids.append(parent) }
        if let turn = store.turns[id], turn.state != .finished { ids.append(turn.requester) }
        return ids
    }

    /// Every session belonging to one, at any depth: those its agent started and its agent's own subagents.
    private func descendants(of id: String) -> [AgentThread] {
        var found: [AgentThread] = []
        var pending = [id]
        var visited: Set<String> = [id]
        while let next = pending.popLast() {
            for child in integrations.threads where parentID(of: child) == next && visited.insert(child.id).inserted {
                found.append(child)
                pending.append(child.id)
            }
        }
        return found
    }

    // MARK: - Helpers

    /// An agent and its session's name, as relayed messages name it.
    private func name(of thread: AgentThread) -> String {
        "\(thread.provider.name) · \(thread.title)"
    }
}
