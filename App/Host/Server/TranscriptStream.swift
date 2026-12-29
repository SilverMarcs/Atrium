import Foundation

/// Each subscriber can be looking at a different depth of the same feed.
@MainActor
final class TranscriptStream {
    let subscription: TranscriptSubscription
    private let taskID: String
    private var window: TranscriptWindow?
    private var sent: [TranscriptMessage]?
    private var revision: UUID?

    /// The connection can disappear before the next subscription arrives.
    /// Keep a few recent bases for conditional requests, never an entire
    /// backlog just because a reader once scrolled through it.
    private final class Recent {
        let taskID: String
        let messages: [TranscriptMessage]

        init(taskID: String, messages: [TranscriptMessage]) {
            self.taskID = taskID
            self.messages = messages
        }
    }

    private static let recent: NSCache<NSUUID, Recent> = {
        let cache = NSCache<NSUUID, Recent>()
        cache.countLimit = 8
        cache.totalCostLimit = 512
        return cache
    }()

    init(taskID: String, subscription: TranscriptSubscription) {
        self.taskID = taskID
        self.subscription = subscription
        window = subscription.window
    }

    func close(disconnected: Bool = false) {
        guard let sent, let revision else { return }
        let retained = disconnected && sent.count <= 512 ? sent : TranscriptWindow.page(in: sent)
        Self.recent.setObject(Recent(taskID: taskID, messages: retained), forKey: revision as NSUUID, cost: retained.count)
    }

    private func cachedBase() -> (UUID, [TranscriptMessage])? {
        let key = window == nil ? subscription.cachedPage?.revision : subscription.cachedRevision
        guard let key, let cached = Self.recent.object(forKey: key as NSUUID),
              cached.taskID == taskID else { return nil }
        if let window {
            guard window.count == cached.messages.count else { return nil }
            return (key, cached.messages)
        }
        guard let count = subscription.cachedPage?.count, count >= 0, count <= cached.messages.count else { return nil }
        return (key, Array(cached.messages.suffix(count)))
    }

    func needsHistory(in messages: [TranscriptMessage]) -> Bool {
        guard let sent else { return false }
        return sent.isEmpty || sent.first?.id == messages.first?.id
    }

    func update(_ messages: [TranscriptMessage], earlier: Bool = false, hasOlder: Bool = false) -> TranscriptUpdate? {
        let page = TranscriptWindow.page(in: messages, resuming: window, earlier: earlier)
        let earlierCount = messages.count - page.count + (hasOlder ? 1 : 0)
        let change: TranscriptUpdate.Change
        if let sent {
            change = .init(from: sent, to: page)
            if case .current = change, window?.earlierCount == earlierCount { return nil }
        } else if let (key, previous) = cachedBase() {
            change = .init(from: previous, to: page)
            revision = key
        } else {
            change = .snapshot(page)
        }
        let update = TranscriptUpdate(subscription: subscription.id, base: revision, earlierCount: earlierCount, change: change)
        revision = update.revision
        window = TranscriptWindow(page, earlierCount: earlierCount)
        sent = page
        return update
    }
}
