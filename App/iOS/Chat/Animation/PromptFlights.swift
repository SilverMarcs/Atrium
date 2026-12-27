import QuartzCore
import SwiftUI
import UIKit

extension PromptFlights {
    func snapshotPanel(_ source: CGRect, in overlay: FlightOverlayView) -> UIView? {
        overlay.window?.resizableSnapshotView(from: source, afterScreenUpdates: false, withCapInsets: .zero)
    }

    func show(_ flight: PromptFlight, in overlay: FlightOverlayView) {
        overlay.layer.addSublayer(flight.layer)
        overlay.superview?.bringSubviewToFront(overlay)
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
            for flight in flights { follow(flight) }
        }
    }

    /// Slides the timeline's content, and the chrome UIKit pins to its
    /// viewport, from where they were before a jump of `delta` points.
    ///
    /// A lazy stack only keeps rows near its scroll view's visible rect, and
    /// the jump has already moved that rect, so the rows leaving the screen
    /// are gone by the time they'd slide out. A picture of the timeline taken
    /// just before the send covers them, sliding with the content.
    private func slide(by delta: CGFloat) {
        guard let scrollView else { return }
        let key = "diffs.sendSlide-\(CACurrentMediaTime())"
        CATransaction.begin()
        if let cover = cover(leaving: delta, in: scrollView) {
            CATransaction.setCompletionBlock { cover.removeFromSuperview() }
        }
        scrollView.layer.add(slide(from: -delta), forKey: key)
        // Offsetting the bounds moves the scroll edge effects and indicators
        // with the content; their own offset takes it back out.
        for view in pinnedSubviews(of: scrollView) {
            let pinned = slide(from: -delta)
            pinned.keyPath = "position"
            view.layer.add(pinned, forKey: key)
        }
        CATransaction.commit()
    }

    /// The part of the picture taken before the send that a jump of `delta`
    /// points takes off screen, placed where those rows are in the content
    /// so it slides out with it, above the content and below the chrome.
    private func cover(leaving delta: CGFloat, in scrollView: UIScrollView) -> UIView? {
        guard let snapshot = snapshot.take(), let content = contentView(of: scrollView) else { return nil }
        let visible = snapshot.visibleRect
        let height = min(abs(delta), visible.height)
        // Moving down through the conversation, the top of what was on
        // screen leaves; moving back, the bottom.
        let strip = CGRect(x: visible.minX, y: delta > 0 ? visible.minY : visible.maxY - height, width: visible.width, height: height)
        let cover = SlideCoverView(frame: strip)
        cover.clipsToBounds = true
        cover.backgroundColor = scrollView.backgroundColor ?? .systemBackground
        snapshot.view.frame = CGRect(origin: CGPoint(x: 0, y: visible.minY - strip.minY), size: visible.size)
        cover.addSubview(snapshot.view)
        scrollView.insertSubview(cover, aboveSubview: content)
        return cover
    }

    /// The timeline's visible content as it is, before a send changes it:
    /// drawn by the render server, without the chrome pinned over it.
    func snapshotTimeline() -> TimelineSnapshot? {
        guard let scrollView, let content = contentView(of: scrollView) else { return nil }
        let visible = scrollView.bounds
        guard let view = content.resizableSnapshotView(
            from: content.convert(visible, from: scrollView), afterScreenUpdates: false, withCapInsets: .zero
        ) else { return nil }
        return TimelineSnapshot(view: view, visibleRect: visible)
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
        scrollView.subviews.first { !($0 is SlideCoverView) && !NSStringFromClass(type(of: $0)).hasPrefix("_UI") }
    }

    /// UIKit's chrome inside the scroll view, which it keeps fixed to the
    /// viewport: the scroll edge effects behind the bars, and the scroll indicators.
    private func pinnedSubviews(of scrollView: UIScrollView) -> [UIView] {
        scrollView.subviews.filter { NSStringFromClass(type(of: $0)).hasPrefix("_UI") }
    }

    /// The conversation moves up as quickly as the scroll it replaces did, so
    /// the sent bubble, on its slower spring, visibly flies in after it.
    private func slide(from offset: CGFloat) -> CABasicAnimation {
        let slide = CABasicAnimation(keyPath: "bounds.origin")
        slide.isAdditive = true
        slide.fromValue = NSValue(cgPoint: CGPoint(x: 0, y: offset))
        slide.toValue = NSValue(cgPoint: .zero)
        slide.duration = 0.25
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        slide.speed = Self.speed
        return slide
    }

    func cancelAll() {
        room?.cancel()
        room = nil
        awaitsRoomScroll = false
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

    /// A view over the window's content, in its coordinates, which UIKit
    /// leaves out of hit testing.
    func overlayView() -> FlightOverlayView? {
        guard let window = scrollView?.window else { return nil }
        if let overlay, overlay.window === window { return overlay }
        overlay?.removeFromSuperview()
        let view = FlightOverlayView(frame: window.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(view)
        overlay = view
        return view
    }
}

/// A picture of the timeline's visible content, and where in the content it was.
struct TimelineSnapshot {
    let view: UIView
    let visibleRect: CGRect
}

/// Covers rows leaving the timeline while its content slides.
private final class SlideCoverView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private extension Optional {
    /// The value, leaving nil behind.
    mutating func take() -> Wrapped? {
        defer { self = nil }
        return self
    }
}

/// Holds flying copies above the window's content; touches pass through.
final class FlightOverlayView: UIView {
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
