import QuartzCore
import SwiftUI
import UIKit

extension PromptFlights {
    func snapshotPanel(_ source: CGRect, in overlay: FlightOverlayView) -> UIView? {
        overlay.window?.resizableSnapshotView(from: source, afterScreenUpdates: false, withCapInsets: .zero)
    }

    func show(_ flight: PromptFlight, in overlay: FlightOverlayView) {
        if let viewport = snapshot?.viewport { overlay.hold(viewport) }
        overlay.layer.addSublayer(flight.layer)
        if room == nil {
            awaitsRoomScroll = true
            settleRoom(after: .milliseconds(250))
        }
    }

    /// Scrolls to make room for a sent prompt without animating, and slides
    /// the content there on the render server as the timeline moves. Copies
    /// on their way follow their rows once it lands.
    ///
    /// Asked for after the update that lays out the prompt's row: in that
    /// update, the timeline above it is still being measured, and a scroll
    /// to hold a prompt sent while the agent works fell short of the top.
    func makeRoom(by scroll: @escaping () -> Void) {
        awaitsRoomScroll = true
        settleRoom(after: .milliseconds(250))
        Task {
            await Task.yield()
            scroll()
            awaitsRoomScroll = false
            // The timeline may already be where the scroll takes it.
            settleRoom(after: .milliseconds(100))
        }
    }

    /// The timeline's offset moved by `delta` points. While a sent prompt's
    /// scroll is landing, the content slides from where it was instead.
    func noteScroll(by delta: CGFloat) {
        guard room != nil, abs(delta) > 0.5 else { return }
        if !reduceMotion { slide(by: delta) }
        // Landed once the update that moved it has laid out the rows there.
        if !awaitsRoomScroll { settleRoom(after: nil) }
    }

    /// Lands the room after `delay`, or once the current update is done.
    private func settleRoom(after delay: Duration?) {
        room?.cancel()
        room = Task { [weak self] in
            if let delay { try? await Task.sleep(for: delay) } else { await Task.yield() }
            guard !Task.isCancelled, let self else { return }
            room = nil
            awaitsRoomScroll = false
            overlay?.releaseViewport()
            for flight in flights { flight.awaitsRoom = false }
        }
    }

    /// Only the conversation and any rows leaving the lazy stack slide.
    /// The scroll view's glass stays put and the prompt flies independently.
    private func slide(by delta: CGFloat) {
        guard let scrollView, let content = contentView(of: scrollView) else { return }
        // SwiftUI can report a positive correction while UIKit is still
        // resting at the top. Only uncover the rows once the glass is back.
        if delta > 0, scrollView.contentOffset.y > -scrollView.adjustedContentInset.top {
            overlay?.releaseViewport()
        }
        let key = "diffs.sendSlide-\(CACurrentMediaTime())"
        let slide = slide(from: delta)
        CATransaction.begin()
        if let cover = cover(in: scrollView, above: content) {
            CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        }
        for view in scrollView.subviews where view === content || view is SlideCoverView {
            view.layer.add(slide, forKey: key)
        }
        CATransaction.commit()
    }

    /// Rows the lazy stack has already discarded still need to slide out.
    private func cover(in scrollView: UIScrollView, above content: UIView) -> UIView? {
        guard let snapshot = snapshot.take() else { return nil }
        let cover = SlideCoverView(frame: snapshot.visibleRect)
        cover.clipsToBounds = true
        cover.backgroundColor = scrollView.backgroundColor ?? .systemBackground
        snapshot.view.frame = cover.bounds
        cover.addSubview(snapshot.view)
        if let frame = snapshot.activityFrame {
            cover.fadeActivity(in: frame)
        }
        scrollView.insertSubview(cover, aboveSubview: content)
        return cover
    }

    /// Capture just the rows. A snapshot of the scroll view would bake a
    /// second copy of the toolbar blur into the moving content.
    func snapshotTimeline() -> TimelineSnapshot? {
        guard let scrollView, let content = contentView(of: scrollView) else { return nil }
        let visible = scrollView.bounds
        let atTop = visible.minY <= -scrollView.adjustedContentInset.top
        let viewport = atTop ? nil : scrollView.snapshotView(afterScreenUpdates: false)
        viewport?.backgroundColor = scrollView.backgroundColor ?? .systemBackground
        guard let view = content.resizableSnapshotView(
            from: content.convert(visible, from: scrollView), afterScreenUpdates: false, withCapInsets: .zero
        ) else { return nil }
        // Measure before the scroll. The same footer can move below the new
        // prompt as soon as it enters the timeline.
        let activityFrame = activityView.flatMap { activity -> CGRect? in
            guard activity.isDescendant(of: content) else { return nil }
            let frame = activity.convert(activity.bounds, to: scrollView)
            guard visible.intersects(frame) else { return nil }
            return frame.offsetBy(dx: -visible.minX, dy: -visible.minY)
        }
        return TimelineSnapshot(view: view, visibleRect: visible, viewport: viewport, activityFrame: activityFrame)
    }

    /// The top trailing corner of a prompt held below the bars.
    func heldDestination() -> CGPoint? {
        guard let scrollView, let window = scrollView.window else { return nil }
        let visible = scrollView.convert(scrollView.bounds, to: window)
        let insets = scrollView.adjustedContentInset
        return CGPoint(x: visible.maxX - insets.right, y: visible.minY + insets.top)
    }

    /// The SwiftUI content of the timeline's scroll view.
    private func contentView(of scrollView: UIScrollView) -> UIView? {
        scrollView.subviews.first { !($0 is SlideCoverView) && !$0.isPinnedToTimelineViewport }
    }

    func cancelAll() {
        snapshot = nil
        room?.cancel()
        room = nil
        awaitsRoomScroll = false
        overlay?.releaseViewport()
        for flight in flights { land(flight, drawingNow: false) }
    }

    func showRow() { scrollView?.window?.layoutIfNeeded() }

    var displayScale: CGFloat { scrollView?.traitCollection.displayScale ?? 3 }
    var flightBackground: CGColor { UIColor.systemBackground.resolvedColor(with: scrollView?.traitCollection ?? .current).cgColor }

    func textOffset(for size: CGSize) -> CGPoint {
        CGPoint(x: ComposerEditor.horizontalInset - PromptBubble.inset, y: ComposerEditor.expandedInsets.top - PromptBubble.verticalInset)
    }

    func styled(_ part: some View) -> some View {
        part.environment(\.dynamicTypeSize, dynamicTypeSize).environment(\.colorScheme, colorScheme)
    }

    /// Pin the copy above the conversation and below the scroll edge glass.
    func overlayView() -> FlightOverlayView? {
        guard let scrollView, let window = scrollView.window, let content = contentView(of: scrollView) else { return nil }
        let view = overlay ?? FlightOverlayView(frame: scrollView.bounds)
        if view.superview !== scrollView {
            scrollView.insertSubview(view, aboveSubview: content)
            view.translatesAutoresizingMaskIntoConstraints = false
            let viewport = scrollView.frameLayoutGuide
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
                view.topAnchor.constraint(equalTo: viewport.topAnchor),
                view.widthAnchor.constraint(equalTo: viewport.widthAnchor),
                view.heightAnchor.constraint(equalTo: viewport.heightAnchor)
            ])
            overlay = view
        }
        // Keep window coordinates when the chat moves between columns on iPad.
        view.bounds.origin = scrollView.convert(scrollView.bounds, to: window).origin
        return view
    }
}

/// A picture of the timeline's visible content, and where in the content it was.
struct TimelineSnapshot {
    let view: UIView
    let visibleRect: CGRect
    let viewport: UIView?
    let activityFrame: CGRect?
}

/// Covers rows leaving the timeline while its content slides.
private final class SlideCoverView: UIView {
    /// Keep the reply and its working time opaque. Fade the snapshot from
    /// the gap above the activity down, uncovering the new label beneath it.
    func fadeActivity(in frame: CGRect) {
        let mask = CALayer()
        mask.frame = bounds
        let reply = CALayer()
        reply.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, frame.minY - ChatMessageSpacing.standard / 2))
        reply.backgroundColor = UIColor.black.cgColor
        mask.addSublayer(reply)
        layer.mask = mask

        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = UIColor.black.cgColor
        fade.toValue = UIColor.clear.cgColor
        fade.duration = 0.1
        fade.speed = PromptFlights.speed
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(fade, forKey: "fade")
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Holds flying copies above the messages in window coordinates; touches pass through.
final class FlightOverlayView: UIView {
    private weak var viewport: UIView?

    /// The shrinking composer can briefly return a short conversation to
    /// its top, where UIKit drops the blur. Hold the old viewport still
    /// until the scroll to the new prompt restores the live effect.
    func hold(_ view: UIView) {
        releaseViewport()
        view.frame = bounds
        addSubview(view)
        viewport = view
    }

    func releaseViewport() {
        viewport?.removeFromSuperview()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Finds the timeline's `UIScrollView`, whose content slides on the render server.
struct TimelineScrollViewFinder: View {
    let flights: PromptFlights

    var body: some View {
        EnclosingScrollViewIntrospector { scrollView in
            flights.scrollView = scrollView
        } onDetach: { scrollView in
            if flights.scrollView === scrollView { flights.scrollView = nil }
        }
        .accessibilityHidden(true)
    }
}

/// Only the live activity moves from above a sent prompt to below it.
/// Keep its space while the old copy fades and the prompt flies in.
struct TimelineStatusFooter: View {
    @Environment(PromptFlights.self) private var flights
    @State private var revealedID: String?
    let footer: ConversationTurns.Footer
    var promptID: String?

    private var movingPromptID: String? {
        guard case .activity = footer, let promptID, flights.flight(for: promptID)?.movesActivity == true else { return nil }
        return promptID
    }

    var body: some View {
        let id = movingPromptID
        let hidden = id != nil && id != revealedID
        TaskChatStatusFooter(footer: footer)
            .background {
                if case .activity = footer { ActivityMarker(flights: flights) }
            }
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? 5 : 0)
            .onChange(of: id, initial: true) {
                guard let id else { return }
                let speed = Double(PromptFlights.speed)
                withAnimation(.easeOut(duration: 0.18 / speed).delay(0.215 / speed)) {
                    revealedID = id
                }
            }
    }
}

/// A weak reference lets the snapshot locate the label at send time
/// without tracking its position on every scroll.
private struct ActivityMarker: UIViewRepresentable {
    let flights: PromptFlights

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        flights.activityView = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
