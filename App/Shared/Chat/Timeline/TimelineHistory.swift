import SwiftUI

/// Reading back to the top loads another page. A button also works for
/// keyboard and VoiceOver users, a short page that fits, or a retry.
struct EarlierMessagesButton: View {
    let host: HostClient
    let taskID: String
    let pin: TimelinePin

    var body: some View {
        let loading = host.isLoadingEarlierMessages(in: taskID)
        Button("Load Earlier Messages", action: load)
            .buttonStyle(.borderless)
            .font(.callout)
            .disabled(!host.canLoadEarlierMessages(in: taskID))
            .opacity(loading ? 0 : 1)
            .overlay {
                if loading { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                // The stack can briefly show its first row as a chat opens.
                guard visible, pin.isReaderScrolling else { return }
                load()
            }
    }

    private func load() {
        guard host.canLoadEarlierMessages(in: taskID) else { return }
        pin.isPinned = false
        pin.endChecks = 0
        Task { await host.loadEarlierMessages(in: taskID) }
    }
}

/// A lazy stack estimates offscreen heights. Restoring a row by ID and
/// where it was in the viewport avoids depending on those estimates.
@MainActor
final class TimelineHistory {
    var viewport: CGFloat = 0
    fileprivate var frames: [String: CGRect] = [:]

    func restore(with proxy: ScrollViewProxy, log: TimelineLog) {
        // Prefer a row near the center. A long reply may be the
        // only visible row and extend past both edges.
        guard let row = frames.filter({ $0.value.maxY > 0 && $0.value.minY < viewport }).min(by: {
            abs($0.value.midY - viewport / 2) < abs($1.value.midY - viewport / 2)
        }) else { return log.note("restore skipped: no visible history anchor") }
        // scrollTo aligns the same fraction of the row and the viewport.
        let travel = viewport - row.value.height
        let y = abs(travel) < 1 ? 0 : row.value.minY / travel
        log.note("restore row=\(TimelineLog.tag(row.key)) anchor=\(y) viewport=\(viewport)")
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(row.key, anchor: UnitPoint(x: 0.5, y: y))
        }
    }
}

extension View {
    /// Only the leading row needs tracking until a request starts. While the
    /// page travels the reader may have scrolled farther into the chat.
    func historyAnchor(_ id: String, in history: TimelineHistory, enabled: Bool) -> some View {
        onGeometryChange(for: CGRect?.self) { proxy in
            enabled ? proxy.frame(in: .scrollView) : nil
        } action: { history.frames[id] = $0 }
        .onDisappear { history.frames[id] = nil }
    }
}
