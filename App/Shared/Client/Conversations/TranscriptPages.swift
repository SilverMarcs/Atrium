import Foundation
import Observation

/// One chat's loaded history. A reconnect replaces the subscription, not
/// the visit. Only closing the last view trims the retained history.
@MainActor
@Observable
final class TranscriptPages {
    var visit: UUID?
    var hasEarlier: Bool { (window?.earlierCount ?? 0) > 0 }
    var canLoadEarlier: Bool { hasEarlier && !refreshing && !loadingEarlier }
    var loadingEarlier = false
    /// The subscribe reply only acknowledges the request. The first update
    /// (including an unchanged revision) finishes the refresh.
    private(set) var refreshing = false
    @ObservationIgnored private(set) var subscription: UUID?
    @ObservationIgnored private var revision: UUID?
    @ObservationIgnored private var retainedCount = 0
    private var window: TranscriptWindow?
    /// Only for older hosts which always send their entire transcript.
    @ObservationIgnored private(set) var legacy: [TranscriptMessage]?

    func subscribe() -> TranscriptSubscription {
        var request = TranscriptSubscription(window: window)
        if window == nil, let revision {
            request.cachedPage = .init(revision: revision, count: retainedCount)
        } else {
            request.cachedRevision = revision
        }
        subscription = request.id
        legacy = nil
        loadingEarlier = false
        refreshing = true
        return request
    }

    func close(_ messages: [TranscriptMessage]) -> [TranscriptMessage] {
        visit = nil
        subscription = nil
        window = nil
        legacy = nil
        loadingEarlier = false
        refreshing = false
        let page = TranscriptWindow.page(in: messages)
        retainedCount = page.count
        return page
    }

    func apply(_ update: TranscriptUpdate, to messages: inout [TranscriptMessage]) -> Bool {
        guard update.subscription == subscription else { return true }
        guard (update.base == nil || revision == update.base), update.change.apply(to: &messages) else {
            revision = nil
            return false
        }
        refreshing = false
        revision = update.revision
        window = TranscriptWindow(messages, earlierCount: update.earlierCount)
        return true
    }

    func legacyPage(_ messages: [TranscriptMessage], earlier: Bool = false) -> [TranscriptMessage] {
        refreshing = false
        legacy = messages
        revision = nil
        let page = TranscriptWindow.page(in: messages, resuming: window, earlier: earlier)
        window = TranscriptWindow(page, earlierCount: messages.count - page.count)
        return page
    }
}
