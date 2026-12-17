import Foundation

/// Visible T3 pages and local prompt bubbles. T3 owns history and resumption.
@MainActor
final class ConversationStore {
    let pages = KeyedState<T3TranscriptPage>()
    let pendingPrompts = KeyedState<[PendingPrompt]>()
    private var sending = Set<UUID>()

    func receive(_ page: T3TranscriptPage, for taskID: String, shown: ((UUID, String) -> Void)?) {
        pages[taskID] = page
        guard let prompts = pendingPrompts[taskID] else { return }
        let pending = unacknowledged(prompts, in: taskID, shown: shown)
        if pending.count != prompts.count { pendingPrompts[taskID] = pending.isEmpty ? nil : pending }
    }

    /// Only existing rows change during streaming. A new subscription always
    /// starts with a full page, including the queue and delivery receipts.
    func replace(_ messages: [TranscriptMessage], in taskID: String) {
        pages.update(taskID) { page in
            for message in messages {
                if let index = page.messages.lastIndex(where: { $0.id == message.id }) {
                    page.messages[index] = message
                }
            }
        }
    }

    /// Once offscreen only sends still awaiting a reply need their text and
    /// attachments, in case they must be returned to the composer.
    func release(_ taskID: String) {
        pages[taskID] = nil
        guard let prompts = pendingPrompts[taskID] else { return }
        let pending = prompts.filter { sending.contains($0.id) }
        pendingPrompts[taskID] = pending.isEmpty ? nil : pending
    }

    func enqueue(_ prompt: PendingPrompt, to taskID: String) {
        var prompts = pendingPrompts[taskID] ?? []
        prompts.append(prompt)
        pendingPrompts[taskID] = prompts
    }

    /// A subscriber may already have the first turn when launch completes.
    /// Preserve prompt IDs for the animation across the draft handoff.
    func promoteDraft(_ draftID: String, to taskID: String, shown: ((UUID, String) -> Void)?) -> [PendingPrompt] {
        if pages[taskID] == nil { pages[taskID] = T3TranscriptPage() }
        guard let moved = pendingPrompts[draftID] else { return [] }
        pendingPrompts[draftID] = nil
        let pending = unacknowledged(moved, in: taskID, shown: shown)
        if !pending.isEmpty { pendingPrompts[taskID] = (pendingPrompts[taskID] ?? []) + pending }
        return pending
    }

    private func unacknowledged(_ prompts: [PendingPrompt], in taskID: String, shown: ((UUID, String) -> Void)?) -> [PendingPrompt] {
        guard let page = pages[taskID], !page.acknowledged.isEmpty else { return prompts }
        return prompts.filter { prompt in
            guard let messageID = page.acknowledged.first(where: { UUID(uuidString: $0) == prompt.id }) else { return true }
            if page.messages.contains(where: { $0.id == messageID }) {
                shown?(prompt.id, messageID)
            }
            return false
        }
    }

    func beganSending(_ id: UUID) {
        sending.insert(id)
    }

    /// Returns true if the prompt is still ours to give back on failure.
    @discardableResult
    func finishedSending(_ id: UUID, in taskID: String, keepBubble: Bool) -> Bool {
        sending.remove(id)
        guard !keepBubble, var prompts = pendingPrompts[taskID],
              let index = prompts.firstIndex(where: { $0.id == id }) else { return false }
        prompts.remove(at: index)
        pendingPrompts[taskID] = prompts.isEmpty ? nil : prompts
        return true
    }

    func footerStatus(for taskID: String, status: AgentThreadStatus) -> AgentThreadStatus {
        pendingPrompts[taskID]?.isEmpty == false && status != .waiting ? .processing : status
    }

    func containsTimelineID(_ id: String, in taskID: String) -> Bool {
        pendingPrompts[taskID]?.contains { $0.timelineID == id } == true
            || pages[taskID]?.messages.contains { $0.id == id } == true
    }
}
