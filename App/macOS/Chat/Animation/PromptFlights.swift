import AppKit
import QuartzCore
import SwiftUI

extension PromptFlights {
  enum Room {
    /// Waiting for the timeline to lay out the prompt's row.
    case waiting(() -> Void)
    /// Asked for after the update that laid out the row.
    case asking
    /// Asked for; the timeline moving next is the scroll landing.
    case scrolling
  }

  func heldDestination() -> CGPoint? {
    guard rowsMaxX > 0 else { return nil }
    return CGPoint(x: rowsMaxX, y: timelineTop + ChatMessageSpacing.standard)
  }

  func snapshotPanel(_ source: CGRect, in overlay: FlightOverlayView) -> NSView? {
    guard let content = overlay.window?.contentView else { return nil }
    let rect = overlay.convert(source, to: content)
    guard let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    content.cacheDisplay(in: rect, to: rep)
    guard let image = rep.cgImage else { return nil }
    let panel = NSView(frame: CGRect(origin: .zero, size: source.size))
    panel.wantsLayer = true
    panel.layer?.contents = image
    panel.layer?.contentsScale = displayScale
    return panel
  }

  func show(_ flight: PromptFlight, in overlay: FlightOverlayView) {
    overlay.layer?.addSublayer(flight.layer)
    // Follow the row once the scroll lands, or if it never asks for one.
    Task { [weak self, weak flight] in
      try? await Task.sleep(for: .milliseconds(250))
      guard let self, let flight, room == nil else { return }
      follow(flight)
    }
  }

  /// Scrolls to make room for a sent prompt once the timeline has laid out
  /// the prompt's row. SwiftUI puts back a scroll it applies in the update
  /// that lays the row out, for a few frames, which showed the timeline
  /// where it was and the prompt low on screen before it jumped up again.
  /// A flying copy follows its row once the scroll lands.
  func makeRoom(by scroll: @escaping () -> Void) {
    room = .waiting(scroll)
    roomDeadline?.cancel()
    // The timeline may already be where the scroll takes it.
    roomDeadline = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self else { return }
      if case .waiting(let scroll) = room { scroll() }
      roomDidLand()
    }
  }

  /// The timeline laid out a change in size, such as a sent prompt's row.
  func noteLayout() {
    guard case .waiting(let scroll) = room else { return }
    room = .asking
    // Asked for after this update, so it lands in the next.
    Task { [weak self] in
      guard let self, case .asking = room else { return }
      scroll()
      room = .scrolling
    }
  }

  private func roomDidLand() {
    guard room != nil else { return }
    room = nil
    roomDeadline?.cancel()
    roomDeadline = nil
    // Wait for the update that landed the scroll to lay out the row.
    for flight in flights where flight.awaitsRoom {
      Task { [weak self, weak flight] in
        await Task.yield()
        if let flight { self?.follow(flight) }
      }
    }
  }

  /// Slides the timeline's content from where it was before a jump of
  /// `delta` points, the scroll that made room for a sent prompt, to where it
  /// is now.
  ///
  /// A lazy stack only keeps rows near its scroll view's visible rect, and
  /// the jump has already moved that rect, so the rows leaving at the top are
  /// gone by the time they'd slide out. A picture of the timeline taken just
  /// before the send covers them, sliding with the content.
  func noteScroll(by delta: CGFloat) {
    if abs(delta) > 0.5, case .scrolling = room { roomDidLand() }
    guard delta > 0.5, isSending, let scrollView, let layer = scrollView.documentView?.layer else { return }
    let flipped = layer.superlayer?.contentsAreFlipped() ?? true
    layer.add(slide(from: flipped ? delta : -delta), forKey: "promptSlide-\(CACurrentMediaTime())")
    guard let snapshot = snapshot.take(), let host = scrollView.layer else { return }
    // Only the rows above the new visible rect are gone: the top `delta`
    // points of what was on screen. A piece of the picture covers just them,
    // and leaves the screen exactly as the slide ends.
    let clip = scrollView.contentView
    let height = min(delta, clip.bounds.height)
    guard let piece = snapshot.image.cropping(to: CGRect(
      x: 0, y: 0, width: CGFloat(snapshot.image.width), height: (height * snapshot.scale).rounded()
    )) else { return }
    let frame = CALayer()
    frame.frame = clip.frame
    frame.masksToBounds = true
    let cover = CALayer()
    cover.contents = piece
    cover.contentsScale = snapshot.scale
    cover.contentsGravity = .resize
    cover.backgroundColor = snapshot.background
    // Where the rows it shows are now, `delta` above where they were: the
    // slide starts it at the top of the visible rect.
    let hostFlipped = host.contentsAreFlipped()
    cover.frame = CGRect(
      x: 0, y: hostFlipped ? -delta : clip.bounds.height - height + delta,
      width: clip.bounds.width, height: height
    )
    frame.addSublayer(cover)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    CATransaction.setCompletionBlock { frame.removeFromSuperlayer() }
    host.addSublayer(frame)
    cover.add(slide(from: hostFlipped ? delta : -delta), forKey: "promptSlide")
    CATransaction.commit()
  }

  /// The conversation moves up as quickly as the scroll it replaces did, so
  /// the sent bubble, on its slower spring, visibly flies in after it.
  private func slide(from offset: CGFloat) -> CABasicAnimation {
    let slide = CABasicAnimation(keyPath: "transform.translation.y")
    slide.isAdditive = true
    slide.fromValue = offset
    slide.toValue = 0
    slide.duration = 0.25
    slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
    slide.speed = Self.speed
    return slide
  }

  /// The timeline's visible content as it is, before a send changes it.
  func snapshotTimeline() -> TimelineSnapshot? {
    guard let scrollView, let window = scrollView.window else { return nil }
    let clip = scrollView.contentView
    guard let rep = clip.bitmapImageRepForCachingDisplay(in: clip.bounds) else { return nil }
    clip.cacheDisplay(in: clip.bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    var background: CGColor?
    scrollView.effectiveAppearance.performAsCurrentDrawingAppearance {
      background = NSColor.windowBackgroundColor.cgColor
    }
    return TimelineSnapshot(image: image, scale: window.backingScaleFactor, background: background)
  }

  func cancelAll() {
    // Called as the timeline goes away, mid-update: nothing to swap in place.
    room = nil
    roomDeadline?.cancel()
    roomDeadline = nil
    for flight in flights { land(flight, drawingNow: false) }
  }

  func showRow() { overlay?.window?.contentView?.layoutSubtreeIfNeeded() }

  var displayScale: CGFloat { scrollView?.window?.backingScaleFactor ?? 2 }

  var flightBackground: CGColor {
    var color = NSColor.windowBackgroundColor.cgColor
    scrollView?.effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.windowBackgroundColor.cgColor }
    return color
  }

  func textOffset(for size: CGSize) -> CGPoint {
    let expanded = size.height > ComposerBarLayout.restingRowHeight
    let left = expanded ? ComposerEditor.horizontalInset : ComposerEditor.restingHorizontalInset
    return CGPoint(x: left - PromptBubble.inset, y: expanded ? ComposerEditor.insets.top - PromptBubble.verticalInset : 0)
  }

  func styled(_ part: some View) -> some View {
    let dark = scrollView?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return part.font(.system(size: fontSize))
      .environment(\.promptPreviewLength, promptPreviewLength)
      .environment(\.colorScheme, dark ? .dark : .light)
  }

  /// A view over the window's content, in its coordinates. It's a sibling of
  /// the content view rather than a subview: SwiftUI's hosting view draws its
  /// own content over views added to it, so a copy there never showed.
  func overlayView() -> FlightOverlayView? {
    if let overlay, overlay.window != nil { return overlay }
    guard let content = scrollView?.window?.contentView, let frame = content.superview else { return nil }
    let view = FlightOverlayView(frame: content.frame)
    view.autoresizingMask = [.width, .height]
    frame.addSubview(view, positioned: .above, relativeTo: content)
    overlay = view
    return view
  }
}

/// A picture of the timeline's visible content.
struct TimelineSnapshot {
  let image: CGImage
  let scale: CGFloat
  let background: CGColor?
}

private extension Optional {
  /// The value, leaving nil behind.
  mutating func take() -> Wrapped? {
    defer { self = nil }
    return self
  }
}

/// Holds flying copies above the window's content; clicks pass through.
final class FlightOverlayView: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Finds the timeline's `NSScrollView`, whose content slides on the render server.
struct TimelineScrollViewFinder: NSViewRepresentable {
  let flights: PromptFlights

  func makeNSView(context: Context) -> FinderView {
    let view = FinderView()
    view.flights = flights
    return view
  }

  func updateNSView(_ nsView: FinderView, context: Context) {
    nsView.flights = flights
  }

  final class FinderView: NSView {
    weak var flights: PromptFlights?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let scrollView = enclosingScrollView { flights?.scrollView = scrollView }
    }
  }
}
