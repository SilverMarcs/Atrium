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
    private var page: HistoryPage?
    private var latest: (page: HistoryPage, updated: Date)?
    private var resumeWindow: TranscriptWindow?
    private var expanded = false

    /// A cold host can rebuild the open window before replacing it. Limit
    /// automatic backfill to the same depth retained for a disconnection.
    func resume(_ window: TranscriptWindow?) -> Bool {
        guard let window, let first = window.firstID, (1...512).contains(window.count),
              page?.messages.foldingReports().contains(where: { $0.id == first }) != true else { return false }
        if let pending = resumeWindow, pending.count >= window.count { return true }
        resumeWindow = window
        return true
    }

    private var earlier: Task<Void, Error>?
    var hasOlder: Bool { page?.before != nil }

    init(taskID: String, integrations: AgentIntegrationStore) {
        self.taskID = taskID
        self.integrations = integrations
    }

    func start(publish: @escaping (HostEvent) -> Void) {
        self.publish = publish
        integrations.transcriptFeeds[taskID] = self
        if let thread = integrations.thread(taskID), let cached = integrations.recentTranscripts.get(thread) {
            page = cached
            current = .transcript(taskID: taskID, messages: cached.messages.foldingReports())
        }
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
        if !needsReload, let latest, let thread = integrations.thread(taskID), thread.updatedAt == latest.updated {
            integrations.recentTranscripts.put(latest.page, for: thread)
        }
        earlier?.cancel()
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
        earlier?.cancel()
        integrations.recentTranscripts.remove(taskID)
        page = nil
        expanded = false
        latest = nil
        resumeWindow = nil
        let event = HostEvent.transcript(taskID: taskID, messages: messages)
        current = event
        publish?(event)
        refresh()
    }

    /// Loading older rows expands the source, without moving any other
    /// subscriber's window. The requesting stream decides how many to reveal.
    func loadEarlier() async throws {
        if let earlier { return try await earlier.value }
        guard let cursor = page?.before, let thread = integrations.thread(taskID) else { return }
        let task = Task {
            var next: HistoryCursor? = cursor
            var seen = Set<HistoryCursor>()
            repeat {
                guard let position = next, seen.insert(position).inserted else {
                    throw IntegrationError(message: "History cursor did not advance.")
                }
                let prefix = try await integrations.historyPage(for: thread, before: position)
                try Task.checkCancellation()
                guard var page, page.before == cursor, publish != nil else { return }
                next = prefix.before
                let ids = Set(page.messages.map(\.id))
                let rows = prefix.messages.filter { !ids.contains($0.id) }
                if !rows.isEmpty || next == nil {
                    page.messages.insert(contentsOf: rows, at: 0)
                    page.before = next
                    expanded = true
                    self.page = page
                    current = .transcript(taskID: taskID, messages: page.messages.foldingReports())
                    return
                }
            } while next != nil
        }
        earlier = task
        defer { earlier = nil }
        try await task.value
    }

    private func show(_ newest: HistoryPage) {
        var updated = newest
        // A rolling latest page may move forward during a visit. Keep the
        // explicitly loaded prefix only when the pages still overlap.
        if expanded, let page, newest.before != nil, let first = newest.messages.first,
           let index = page.messages.firstIndex(where: { $0.id == first.id }), index > 0 {
            updated.messages.insert(contentsOf: page.messages[..<index], at: 0)
            updated.before = page.before
        }
        page = updated
        let event = HostEvent.transcript(taskID: taskID, messages: updated.messages.foldingReports())
        current = event
        publish?(event)
    }

    private func load() async {
        let reading = revision
        guard let thread = integrations.thread(taskID) else { return }
        do {
            let preview: (HistoryPage) -> Void = { [weak self] partial in
                guard let self, self.revision == reading, self.current == nil, self.resumeWindow == nil, !Task.isCancelled else { return }
                self.show(partial)
            }
            var newest = try await integrations.historyPage(for: thread, preview: current == nil && resumeWindow == nil ? preview : nil)
            guard reading == revision, !Task.isCancelled else { return }
            self.latest = (newest, thread.updatedAt)
            if let window = resumeWindow {
                resumeWindow = nil
                expanded = true
                var seen = Set<HistoryCursor>()
                // An offline reply can push the previous first row off a page
                // even if the count is unchanged. Limit work for vanished IDs.
                while newest.messages.count < 512, let cursor = newest.before,
                      !newest.messages.foldingReports().contains(where: { $0.id == window.firstID }),
                      seen.count < 32, seen.insert(cursor).inserted {
                    let prefix = try await integrations.historyPage(for: thread, before: cursor)
                    guard reading == revision, !Task.isCancelled else { return }
                    let known = Set(newest.messages.map(\.id))
                    newest.messages.insert(contentsOf: prefix.messages.filter { !known.contains($0.id) }, at: 0)
                    newest.before = prefix.before
                }
            }
            show(newest)
        } catch {
            guard reading == revision, !Task.isCancelled else { return }
            let failure = HostEvent.transcriptUnavailable(taskID: taskID, message: error.localizedDescription)
            if page == nil { current = failure }
            publish?(failure)
        }
    }
}
