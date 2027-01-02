import QuartzCore
import SwiftUI
import UIKit

extension PromptFlights {
    func snapshotPanel(_ source: CGRect, in overlay: FlightOverlayView) -> UIView? {
        overlay.window?.resizableSnapshotView(from: source, afterScreenUpdates: false, withCapInsets: .zero)
    }

    func statusPicture(_ frame: CGRect, in overlay: FlightOverlayView) -> StatusPicture? {
        snapshotPanel(frame, in: overlay).map { StatusPicture(layer: $0.layer, view: $0) }
    }

    func show(_ flight: PromptFlight, in overlay: FlightOverlayView) {
        // Keyboard dismissal and moving the working timer can cause several
        // offset corrections. The old messages and the prompt instead start
        // together and meet at the same gap they will have in the live rows.
        if let snapshot = snapshot.take() {
            let distance = min(overlay.bounds.height, snapshot.promptTop - flight.layer.position.y)
            timelineLog?.note("slide distance=\(distance)")
            overlay.slide(snapshot, by: distance, animation: slide(from: distance))
        }
        timelineLog?.flight("show", flight)
        overlay.layer.addSublayer(flight.layer)
        if room == nil {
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
        cancelRoomScroll()
        room?.cancel()
        room = nil
        pendingScroll = Task { [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            pendingScroll = nil
            if let scrollView, scrollView.isDecelerating {
                timelineLog?.note("scroll stop deceleration")
                scrollView.stopScrollingAndZooming()
            }
            // Start listening before the request. A synchronous layout can
            // report the final offset inside scrollTo.
            settleRoom(after: .milliseconds(100))
            scroll()
        }
    }

    // While an explicit send is pending it will use the final history
    // height and prompt offset. Intermediate measurements need no scroll.
    var hasPendingScroll: Bool { pendingScroll != nil }

    func cancelRoomScroll() {
        guard let pendingScroll else { return }
        pendingScroll.cancel()
        self.pendingScroll = nil
        timelineLog?.note("send scroll cancelled")
        settleRoom(after: nil)
    }

    func noteScroll(by delta: CGFloat) {
        guard room != nil, !hasPendingScroll, abs(delta) > 0.5 else { return }
        settleRoom(after: nil)
    }

    /// Lands the room after `delay`, or once the current update is done.
    private func settleRoom(after delay: Duration?) {
        room?.cancel()
        room = Task { [weak self] in
            if let delay { try? await Task.sleep(for: delay) } else { await Task.yield() }
            guard !Task.isCancelled, let self else { return }
            room = nil
            for flight in flights where flight.awaitsRoom { followRow(flight) }
        }
    }

    func timelineEndAtRest() -> TimelineEnd? {
        guard let anchorSpace, let scrollView, let held = heldDestination() else { return nil }
        let insets = scrollView.adjustedContentInset
        let height = scrollView.bounds.height - insets.top - insets.bottom + anchorSpace.coveredHeight
        let offset = scrollView.contentOffset.y + insets.top
        // The marker isn't laid out while the reader is far above it.
        let end = timelineEnd.flatMap { marker in
            marker.window != nil && marker.isDescendant(of: scrollView) ? marker.convert(marker.bounds, to: scrollView).minY : nil
        } ?? scrollView.contentSize.height + height
        // With the keyboard gone, the timeline can't stay scrolled past its end.
        let maxOffset = max(0, scrollView.contentSize.height - height)
        let overscroll = max(0, offset - maxOffset)
        return TimelineEnd(
            top: held.y, y: end - offset + overscroll,
            height: height, fits: scrollView.contentSize.height <= height + 1)
    }

    /// Capture just the rows. The toolbar and scroll edge stay live.
    func snapshotTimeline() -> TimelineSnapshot? {
        guard let scrollView, let window = scrollView.window,
              let content = contentView(of: scrollView) else { return nil }
        let visible = scrollView.bounds
        guard let view = content.resizableSnapshotView(
            from: content.convert(visible, from: scrollView), afterScreenUpdates: false, withCapInsets: .zero
        ) else { return nil }
        // The end marker can be many screens below the reader. Slide
        // just far enough for all the visible rows to leave the screen.
        let viewport = scrollView.convert(visible, to: window)
        var promptTop = viewport.maxY + viewport.height
        if let timelineEnd, timelineEnd.isDescendant(of: content) {
            promptTop = min(promptTop, timelineEnd.convert(timelineEnd.bounds, to: window).minY)
        }
        return TimelineSnapshot(view: view, promptTop: promptTop, endsAtPrompt: false)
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
        scrollView.subviews.first { !$0.isPinnedToTimelineViewport }
    }

    func cancelAll() {
        snapshot = nil
        cancelRoomScroll()
        room?.cancel()
        room = nil
        overlay?.releaseViewport()
        for flight in flights { land(flight, drawingNow: false) }
    }

    func showRow() { scrollView?.window?.layoutIfNeeded() }

    var displayScale: CGFloat { scrollView?.traitCollection.displayScale ?? 3 }
    var flightBackground: CGColor { UIColor.systemBackground.resolvedColor(with: scrollView?.traitCollection ?? .current).cgColor }

    func textOffset(for size: CGSize) -> CGPoint {
        CGPoint(x: ComposerEditor.horizontalInset - PromptBubble.inset, y: ComposerEditor.topInset - PromptBubble.verticalInset)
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

/// The rows before a send, with the next prompt's starting line in window coordinates.
struct TimelineSnapshot {
    let view: UIView
    let promptTop: CGFloat
    /// What's below goes at once rather than fading.
    var endsAtPrompt: Bool

    /// The live activity moves below the new prompt. Fade just the part of
    /// the picture below the previous message while it slides away.
    @MainActor
    func fadeActivity(below y: CGFloat) {
        guard y < view.bounds.height else { return }
        let mask = CALayer()
        mask.frame = view.bounds
        let reply = CALayer()
        reply.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: max(0, y))
        reply.backgroundColor = UIColor.black.cgColor
        mask.addSublayer(reply)
        view.layer.mask = mask
        guard !endsAtPrompt else { return }

        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = UIColor.black.cgColor
        fade.toValue = UIColor.clear.cgColor
        fade.duration = 0.1
        fade.speed = PromptFlights.speed
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        mask.add(fade, forKey: "fade")
    }
}

/// Holds flying copies above the messages in window coordinates; touches pass through.
final class FlightOverlayView: UIView {
    private weak var viewport: UIView?

    func slide(_ snapshot: TimelineSnapshot, by distance: CGFloat, animation: CAAnimation) {
        releaseViewport()
        let cover = UIView(frame: bounds)
        cover.backgroundColor = .systemBackground
        cover.clipsToBounds = true
        snapshot.view.frame = cover.bounds.offsetBy(dx: 0, dy: -distance)
        cover.addSubview(snapshot.view)
        addSubview(cover)
        viewport = cover

        CATransaction.begin()
        CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        snapshot.fadeActivity(below: snapshot.promptTop - bounds.minY)
        snapshot.view.layer.add(animation, forKey: "diffs.sendSlide")
        CATransaction.commit()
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

/// The outgoing timeline can still lay out or detach after the new one appears.
/// Only the newest observer supplies the scroll view for sends.
struct TimelineScrollViewFinder: UIViewRepresentable {
    let flights: PromptFlights

    func makeUIView(context: Context) -> EnclosingScrollViewObserverView {
        let view = EnclosingScrollViewObserverView()
        view.isUserInteractionEnabled = false
        flights.timelineObserver = view
        return view
    }

    func updateUIView(_ uiView: EnclosingScrollViewObserverView, context: Context) {}
}

/// A weak reference to its view locates the next prompt or the agent's status
/// at send time, without tracking its position on every scroll.
struct TimelineMarker: UIViewRepresentable {
    let flights: PromptFlights
    let view: ReferenceWritableKeyPath<PromptFlights, UIView?>

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        flights[keyPath: self.view] = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
