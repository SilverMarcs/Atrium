import Foundation
import Observation

/// Prompts waiting for their task's turn to end, at most one per task:
/// prompts queued while one waits are added to it, from the same sender.
/// Each goes to its agent once the agent is done; a person's stop hands it
/// back instead. Saved as they change, so a relaunch keeps them. Task lists
/// observe it to show what waits.
@MainActor
@Observable
final class PromptQueue {
    nonisolated struct Entry: Codable, Sendable {
        var id: UUID
        var text: String
        /// JPEG data, as sent.
        var images: [Data]
        /// Small previews of `images`, for task lists.
        var previews: [Data]
        /// The session whose agent queued it, which gets its turn's result;
        /// nil for the user's own.
        var requester: String?
        /// Paired tools also have a permission ceiling, even without a local requester.
        var ceiling: PermissionMode?
        /// Also saved while dispatching. A crash after a write must never
        /// turn an unacknowledged prompt into an automatic retry.
        var requiresReview: Bool?

        /// Adds a prompt queued after this one.
        mutating func add(_ text: String, images: [Data]) {
            self.text = QueuedPrompt.joined(text, to: self.text)
            self.images += images
            previews += images.compactMap(TranscriptImage.thumbnail)
        }
    }

    private(set) var entries: [String: Entry] = [:] { didSet { save() } }
    /// Prompts on their way to their agents, by task ID.
    private var sending = Set<String>()

    var isSending: Bool { !sending.isEmpty }
    /// While everything's being stopped, what waits stays queued.
    @ObservationIgnored var isHeld = false

    /// Sends a prompt that waited, as its sender would have: the user's
    /// directly, an agent's as a turn that reports back to it.
    @ObservationIgnored var deliver: ((Entry, AgentThread) async throws -> Void)?
    /// Publishes the task list, so clients see a prompt is being sent before
    /// its turn's first event reaches them.
    @ObservationIgnored var onSend: (() -> Void)?
    @ObservationIgnored private let integrations: AgentIntegrationStore
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var isSaveScheduled = false

    /// How long an agent stays done before its prompt goes, so a status
    /// that settles a moment later, or results reported back to it, go first.
    private static let settleDelay: Duration = .seconds(1)

    init(integrations: AgentIntegrationStore, file: URL) {
        self.integrations = integrations
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    /// Queues a prompt for the task, added to any prompt already waiting
    /// from the same sender. One that starts waiting takes `id`.
    /// - Returns: False if the previous message is held, in flight or belongs to another sender.
    func add(_ text: String, images: [Data], to taskID: String, as id: UUID, from requester: String? = nil, ceiling: PermissionMode? = nil) -> Bool {
        guard let waiting = entries[taskID] else {
            entries[taskID] = Entry(
                id: id, text: text, images: images, previews: images.compactMap(TranscriptImage.thumbnail), requester: requester, ceiling: ceiling)
            return true
        }
        guard waiting.requiresReview != true, waiting.requester == requester, waiting.ceiling == ceiling else { return false }
        entries[taskID]?.add(text, images: images)
        return true
    }

    /// Removes the task's waiting prompt.
    func take(from taskID: String) -> Entry? {
        guard !sending.contains(taskID) else { return nil }
        return entries.removeValue(forKey: taskID)
    }

    /// Returns a prompt taken from the queue, ahead of anything its sender
    /// queued since. Someone else's queued since keeps its place.
    func putBack(_ entry: Entry, to taskID: String) {
        var restored = entry
        if let queued = entries[taskID] {
            guard queued.requester == entry.requester, queued.ceiling == entry.ceiling else { return }
            restored.add(queued.text, images: queued.images)
        }
        entries[taskID] = restored
    }

    func remove(_ taskID: String) {
        entries[taskID] = nil
    }

    /// Follows a thread's status: its prompt goes once its agent is done.
    func observe(_ thread: AgentThread) {
        if isReady(thread) { Task { await sendAfterSettling(thread.id) } }
    }

    /// What the task's clients show waiting.
    func queuedPrompt(for taskID: String) -> QueuedPrompt? {
        guard let entry = entries[taskID] else { return nil }
        var prompt = QueuedPrompt(
            id: entry.id, text: entry.text, images: entry.previews,
            isSending: sending.contains(taskID), isFromAgent: entry.requester != nil)
        if !prompt.isSending { prompt.requiresReview = entry.requiresReview }
        return prompt
    }

    private func isReady(_ thread: AgentThread) -> Bool {
        guard !isHeld, let entry = entries[thread.id], entry.requiresReview != true else { return false }
        return thread.status == .done || thread.status == .idle
    }

    private func sendAfterSettling(_ taskID: String) async {
        let id = entries[taskID]?.id
        try? await Task.sleep(for: Self.settleDelay)
        guard let thread = integrations.threads.first(where: { $0.id == taskID }), isReady(thread),
              let entry = entries[taskID], entry.id == id, let deliver else { return }
        guard persistDispatch(to: taskID) else { return }
        sending.insert(taskID)
        onSend?()
        do {
            try await deliver(entry, thread)
            if entries[taskID]?.id == entry.id { entries[taskID] = nil }
        } catch {
            integrations.actionError = error.localizedDescription
        }
        sending.remove(taskID)
        onSend?()
    }

    /// Persist before sending. A regular coalesced save could run after a
    /// provider accepted the prompt, leaving an auto-sendable copy on disk.
    private func persistDispatch(to taskID: String) -> Bool {
        entries[taskID]?.requiresReview = true
        do {
            try writeEntries()
            return true
        } catch {
            integrations.actionError = error.localizedDescription
            return false
        }
    }

    private func writeEntries() throws {
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }

    /// Writes once the current change is through, however much it touched.
    private func save() {
        guard !isSaveScheduled else { return }
        isSaveScheduled = true
        Task {
            isSaveScheduled = false
            try? writeEntries()
        }
    }
}
