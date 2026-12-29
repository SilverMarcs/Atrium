import Foundation

/// Cursors never leave the host. A client requests earlier rows relative
/// to its own subscription, even if another client has already read them.
nonisolated enum HistoryCursor: Hashable, Sendable {
    case codex(String)
    case claude(offset: UInt64, parent: String)
    case antigravity(Int)
    case inherited(Int)
}

nonisolated struct HistoryPage: Sendable {
    static let turns = 10
    var messages: [TranscriptMessage]
    var before: HistoryCursor?

    static func slice(_ messages: [TranscriptMessage], before end: Int?, cursor: (Int) -> HistoryCursor) -> Self {
        let end = min(messages.count, max(0, end ?? messages.count))
        let page = TranscriptWindow.page(in: Array(messages.prefix(end)))
        return HistoryPage(messages: page, before: end > page.count ? cursor(end - page.count) : nil)
    }
}

/// An unsubscribed feed retains only a small, immediately displayable base.
/// A cache hit is always followed by validation against the provider.
@MainActor
final class RecentTranscripts {
    private final class Entry {
        let page: HistoryPage
        let updated: Date
        init(_ page: HistoryPage, _ updated: Date) { self.page = page; self.updated = updated }
    }
    private let cache = NSCache<NSString, Entry>()
    init() {
        cache.countLimit = 24
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    func get(_ thread: AgentThread) -> HistoryPage? {
        guard let entry = cache.object(forKey: thread.id as NSString), entry.updated == thread.updatedAt else { return nil }
        return entry.page
    }

    func put(_ page: HistoryPage, for thread: AgentThread) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard page.messages.count <= 512, let cost = try? encoder.encode(page.messages).count, cost <= 2 * 1024 * 1024 else {
            return remove(thread.id)
        }
        cache.setObject(Entry(page, thread.updatedAt), forKey: thread.id as NSString, cost: cost)
    }

    func remove(_ id: String) { cache.removeObject(forKey: id as NSString) }
}
