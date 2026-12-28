import Foundation

/// A task's conversation, reloaded whenever its agent reports a change while a
/// client follows it. Bursts of changes during a busy turn are coalesced.
@MainActor
final class TranscriptFeed: TopicFeed {
    let taskID: String
    private(set) var current: HostEvent?

    private let integrations: AgentIntegrationStore
    private var publish: ((HostEvent) -> Void)?
    private var reload: Task<Void, Never>?
    private var needsReload = false
    private var revision = 0

    init(taskID: String, integrations: AgentIntegrationStore) {
        self.taskID = taskID
        self.integrations = integrations
    }

    func start(publish: @escaping (HostEvent) -> Void) {
        self.publish = publish
        integrations.transcriptFeeds[taskID] = self
        // Live events for a conversation only flow once it's open. A settled
        // chat has none and shows its saved history, so reading it starts no agent.
        if let thread = integrations.threads.first(where: { $0.id == taskID }), !integrations.settledThreadIDs.contains(thread.id) {
            Task { [weak self, integrations] in
                do {
                    try await integrations.openConversation(thread)
                } catch {
                    // Codex may have already shown saved messages. Read again
                    // to reattach or surface the failure through the feed.
                    if thread.provider == .codex, self?.publish != nil { self?.refresh() }
                }
            }
        }
        refresh()
    }

    func stop() {
        if integrations.transcriptFeeds[taskID] === self { integrations.transcriptFeeds[taskID] = nil }
        publish = nil
        reload?.cancel()
        reload = nil
    }

    func refresh() {
        needsReload = true
        guard reload == nil else { return }
        reload = Task { [weak self] in
            while let self, self.needsReload, !Task.isCancelled {
                self.needsReload = false
                await self.load()
                try? await Task.sleep(for: .milliseconds(300))
            }
            self?.reload = nil
        }
    }

    /// Publish before the edit is acknowledged so the replacement prompt
    /// anchors to the retained history. Ignore any pre-rewind read in flight.
    func rewound(to messages: [TranscriptMessage]) {
        revision += 1
        let event = HostEvent.transcript(taskID: taskID, messages: messages)
        current = event
        publish?(event)
        refresh()
    }

    private func load() async {
        let reading = revision
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else { return }
        let event: HostEvent
        do {
            // Other agents' reports fold into the reply, which tells of them.
            event = .transcript(taskID: taskID, messages: try await integrations.transcript(for: thread).foldingReports())
        } catch {
            event = .transcriptUnavailable(taskID: taskID, message: error.localizedDescription)
        }
        guard reading == revision, !Task.isCancelled, let publish else { return }
        current = event
        publish(event)
    }
}
