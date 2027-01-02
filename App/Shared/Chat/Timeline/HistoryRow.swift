import SwiftUI

/// Each message owns its space even when its expensive text, images or
/// embedded pages are offscreen. Measuring one reply never changes the
/// heights reserved for the rest of the conversation.
struct HistoryRow<Content: View>: View {
    let keepMounted: Bool
    let pin: TimelinePin
    let taskID: TaskRef
    let log: TimelineLog
    @Environment(PromptFlights.self) private var flights
    // A row leaving the latest turn can already have an exact measurement.
    @State var reservedHeight: CGFloat? = nil

    @ViewBuilder let content: () -> Content

    #if os(macOS)
    // Show More survives unloading a prompt far outside the viewport.
    @State private var promptExpanded = false
    #endif
    @State private var nearby = false

    var body: some View {
        let mounted = keepMounted || nearby
        VStack(spacing: 0) {
            if mounted {
                content()
                    #if os(macOS)
                    .environment(\.promptExpansion, $promptExpanded)
                    #endif
            } else {
                Color.clear.frame(height: reservedHeight ?? 160)
                    .accessibilityHidden(true)
            }
        }
        .onGeometryChange(for: HistoryRowPlacement.self) { proxy in
            // The converted frame's height can drift by a fraction of a
            // point on every scroll. Only the local size measures a resize.
            HistoryRowPlacement(top: proxy.frame(in: .scrollView).minY, height: proxy.size.height,
                                viewportHeight: proxy.bounds(of: .scrollView)?.height ?? 0)
        } action: { old, new in
            if mounted, reservedHeight != new.height { reservedHeight = new.height }
            if nearby != new.isNearby { nearby = new.isNearby }
            let delta = new.adjustment(from: old, isReading: pin.isReading)
            if delta != 0 { preserveReadingPosition(by: delta) }
        }
    }

    /// Apply just the change above the reader to the native viewport.
    /// Starting a new scroll here would interrupt an ongoing gesture.
    private func preserveReadingPosition(by delta: CGFloat) {
        guard flights.visibleTask == taskID, let scroll = flights.scrollView else { return }
        log.note("history adjustment=\(String(format: "%.1f", delta))")
        #if os(macOS)
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        origin.y += delta
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        #else
        scroll.contentOffset.y += delta
        #endif
    }
}
