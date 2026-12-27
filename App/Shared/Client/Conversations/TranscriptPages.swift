import Foundation
import Observation

/// One chat's loaded history. A reconnect replaces the subscription, not
/// the visit. Only closing the last view trims the retained history.
@MainActor
@Observable
final class TranscriptPages {
    var visit: UUID?
    var hasEarlier: Bool { (window?.earlierCount ?? 0) > 0 }
    var loading = false
    @ObservationIgnored private(set) var subscription: UUID?
    @ObservationIgnored private var revision: UUID?
    private var window: TranscriptWindow?
    /// Only for older hosts which always send their entire transcript.
    @ObservationIgnored private(set) var legacy: [TranscriptMessage]?

    func subscribe() -> TranscriptSubscription {
        let request = TranscriptSubscription(window: window, cachedRevision: revision)
        subscription = request.id
        legacy = nil
        loading = false
        return request
    }

    func close(_ messages: [TranscriptMessage]) -> [TranscriptMessage] {
        visit = nil
        subscription = nil
        window = nil
        legacy = nil
        loading = false
        return TranscriptWindow.page(in: messages)
    }

    func apply(_ update: TranscriptUpdate, to messages: inout [TranscriptMessage]) -> Bool {
        guard update.subscription == subscription else { return true }
        guard (update.base == nil || revision == update.base), update.change.apply(to: &messages) else {
            revision = nil
            return false
        }
        revision = update.revision
        window = TranscriptWindow(messages, earlierCount: update.earlierCount)
        return true
    }

    func legacyPage(_ messages: [TranscriptMessage], earlier: Bool = false) -> [TranscriptMessage] {
        legacy = messages
        revision = nil
        let page = TranscriptWindow.page(in: messages, resuming: window, earlier: earlier)
        window = TranscriptWindow(page, earlierCount: messages.count - page.count)
        return page
    }
}
