import QuartzCore
import SwiftUI

/// One copy of each outgoing prompt moves independently of the live composer.
/// The render server runs the animation while the app lays out the new rows.
/// UIKit and AppKit supply the snapshots, scroll handling and window overlay.
@MainActor
@Observable
final class PromptFlights {
    private(set) var flights: [PromptFlight] = []
    /// A send can wait for dictation or an edit while the screen changes chats.
    @ObservationIgnored var visibleTask: TaskRef?
    @ObservationIgnored var panelFrame = CGRect.zero
    /// The composer's thumbnails in send order, including originals when editing.
    @ObservationIgnored var imageFrames: [Int: CGRect] = [:]
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored var skillNames: Set<String> = []
    @ObservationIgnored var rowWidth: CGFloat = 0
    @ObservationIgnored weak var overlay: FlightOverlayView?
    @ObservationIgnored var snapshot: TimelineSnapshot?
    @ObservationIgnored private var sentAt: CFTimeInterval = 0

    #if os(iOS)
    @ObservationIgnored var dynamicTypeSize: DynamicTypeSize = .large
    @ObservationIgnored var colorScheme: ColorScheme = .light
    @ObservationIgnored weak var scrollView: UIScrollView?
    @ObservationIgnored var room: Task<Void, Never>?
    @ObservationIgnored var awaitsRoomScroll = false
    #else
    @ObservationIgnored var fontSize: CGFloat = 13
    @ObservationIgnored var promptPreviewLength = EnvironmentValues().promptPreviewLength
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored var rowsMaxX: CGFloat = 0
    @ObservationIgnored var timelineTop: CGFloat = 0
    @ObservationIgnored var room: Room?
    @ObservationIgnored var roomDeadline: Task<Void, Never>?
    #endif

    /// A scroll for a sent prompt jumps to its destination while its snapshot slides.
    var isSending: Bool { CACurrentMediaTime() - sentAt < 0.5 }

    func willSend() {
        sentAt = reduceMotion ? 0 : CACurrentMediaTime()
        snapshot = reduceMotion ? nil : snapshotTimeline()
    }

    /// Matches the spring the bubble flew with before (response 0.36, damping 0.8).
    static let response: CGFloat = 0.36
    static let bounce: CGFloat = 0.2

    /// The copy heads for the top of the timeline at once. Its images and
    /// text start at their own positions and share one landing and handoff.
    func begin(_ promptID: PendingPrompt.ID, text: String, images: [Data]) {
        defer { imageFrames.removeAll() }
        let source = panelFrame
        guard !reduceMotion, rowWidth > 0, !source.isEmpty, let overlay = overlayView(),
              let destination = heldDestination() else { return }
        // Even hardware-keyboard repeats keep only a few copies.
        if flights.count >= 8, let oldest = flights.first { land(oldest) }
        // Register before drawing. Rendering the copy can lay out the row,
        // which needs to know it's already flying to stay hidden.
        let flight = PromptFlight(rowID: PendingPrompt.timelineID(promptID), destination: destination)
        flights.append(flight)
        // Capture the filled glass before rendering the row can update the composer.
        if !text.isEmpty { flight.panel = snapshotPanel(source, in: overlay) }
        let layer = flight.layer

        // All parts share the same start time and hand off in one frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak flight] in
            MainActor.assumeIsolated {
                guard let self, let flight else { return }
                self.land(flight)
            }
        }
        defer { CATransaction.commit() }

        let spacing = PromptImageThumbnail.spacing
        let available = rowWidth - CGFloat(images.count - 1) * spacing
        let side = images.isEmpty ? 0 : min(PromptImageThumbnail.defaultSize, available / CGFloat(images.count))
        for (index, data) in images.enumerated() {
            let distance = CGFloat(images.count - index - 1) * (side + spacing)
            let frame = imageFrames[index] ?? CGRect(origin: source.origin, size: CGSize(width: side, height: side))
            guard let image = render(PromptImageThumbnail(data: data), width: side) else { return land(flight) }
            fly(image, in: layer, from: frame, to: CGPoint(x: -distance, y: 0))
        }
        if !text.isEmpty {
            let bubble = PromptBubble(text: text, accent: Color("AccentColor"), showsBackground: flight.panel == nil)
            guard let image = render(bubble, width: rowWidth - UserMessageView.bubbleInset) else { return land(flight) }
            let top = images.isEmpty ? 0 : side + UserMessageView.imageGap
            fly(image, in: layer, from: source, to: CGPoint(x: 0, y: top), panel: flight.panel?.layer)
        }
        show(flight, in: overlay)
        // A row that never lays out shows anyway.
        flight.expiry = Task { [weak self, weak flight] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let flight else { return }
            land(flight)
        }
    }

    func follow(_ flight: PromptFlight) {
        guard flight.awaitsRoom else { return }
        flight.awaitsRoom = false
        if let frame = flight.laidOut { noteDestination(flight, frame: frame) }
    }

    func flight(for rowID: String) -> PromptFlight? {
        flights.first { $0.rowID == rowID }
    }

    /// Follow the top trailing corner of the whole row, once the timeline
    /// has scrolled for it. A confirmation can replace the row mid-flight.
    func noteDestination(_ flight: PromptFlight, frame: CGRect) {
        guard flights.contains(where: { $0 === flight }), frame.width > 0 else { return }
        if flight.awaitsRoom {
            flight.laidOut = frame
            return
        }
        let target = CGPoint(x: frame.maxX, y: frame.minY)
        let previous = flight.layer.position
        if target != previous {
            retarget(flight, by: CGPoint(x: target.x - previous.x, y: target.y - previous.y))
        }
    }

    /// Move the whole composer up before narrowing it, so its buttons
    /// stay intact until the draft gives way to the message.
    private func fly(_ image: RenderedPart, in container: CALayer, from source: CGRect, to target: CGPoint, panel: CALayer? = nil) {
        let layer = CALayer()
        layer.bounds = CGRect(origin: .zero, size: image.size)
        // Keep the top edge in step with the attachments as the panel shrinks.
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        layer.position = target
        container.addSublayer(layer)

        let lift = spring("position.y", from: source.minY - container.position.y, to: target.y)
        let delay = panel == nil ? 0 : 0.04
        var animations: [CAAnimation] = [
            lift,
            spring("position.x", from: source.maxX - container.position.x, to: target.x, delay: delay),
            spring("bounds.size", from: source.size, to: image.size, delay: delay)
        ]
        if let panel {
            morph(panel, into: image, on: layer, after: delay)
            // Keep earlier messages from showing through the moving text
            // until the timeline has slid out of its way.
            let backdrop = CABasicAnimation(keyPath: "backgroundColor")
            backdrop.fromValue = flightBackground
            backdrop.toValue = CGColor(gray: 0, alpha: 0)
            backdrop.duration = 0.25
            backdrop.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animations.append(backdrop)
            animations.append(spring("cornerRadius", from: ComposerBarLayout.cornerRadius, to: layer.cornerRadius, delay: delay))
        } else {
            layer.contents = image.image
            layer.contentsScale = image.scale
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = lift.settlingDuration + delay
        group.speed = Self.speed
        layer.add(group, forKey: "flight")
    }

    /// The tint fills the changing bounds. The letters keep their natural
    /// size and move from the editor's insets to the bubble's.
    private func morph(_ panel: CALayer, into image: RenderedPart, on layer: CALayer, after delay: CFTimeInterval) {
        layer.contents = render(Rectangle().fill(Color("AccentColor").quinary).frame(height: 1), width: 1)?.image
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = PromptBubble.cornerRadius

        let text = CALayer()
        text.contents = image.image
        text.contentsScale = image.scale
        text.frame = layer.bounds
        layer.addSublayer(text)
        let inset = textOffset(for: panel.bounds.size)
        let adjust = spring("position", from: inset, to: CGPoint.zero)
        adjust.isAdditive = true
        adjust.speed = Self.speed
        text.add(adjust, forKey: "inset")

        panel.frame.origin = .zero
        layer.addSublayer(panel)
        panel.opacity = 0
        // Swap on one frame. A crossfade doubles the letters when text rewraps.
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.duration = delay
        hold.speed = Self.speed
        hold.fromValue = 1
        hold.toValue = 1
        panel.add(hold, forKey: "panel")
        hold.fromValue = 0
        hold.toValue = 0
        text.add(hold, forKey: "text")
    }

    private func spring(_ keyPath: String, from: Any, to: Any, delay: CFTimeInterval = 0) -> CASpringAnimation {
        let animation = CASpringAnimation(perceptualDuration: Self.response, bounce: Self.bounce)
        animation.keyPath = keyPath
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = delay
        animation.fillMode = .backwards
        animation.duration = animation.settlingDuration
        return animation
    }

    /// The row moved under a flying copy: the copy's target moves with it and
    /// an additive spring carries the copy over, without a jump.
    private func retarget(_ flight: PromptFlight, by delta: CGPoint) {
        let layer = flight.layer
        let catchUp = CASpringAnimation(perceptualDuration: Self.response * 0.6, bounce: 0)
        catchUp.keyPath = "position"
        catchUp.isAdditive = true
        catchUp.fromValue = CGPoint(x: -delta.x, y: -delta.y)
        catchUp.toValue = CGPoint.zero
        catchUp.duration = catchUp.settlingDuration
        catchUp.speed = Self.speed
        Self.withoutAnimation {
            layer.position = CGPoint(x: layer.position.x + delta.x, y: layer.position.y + delta.y)
            layer.add(catchUp, forKey: "retarget-\(CACurrentMediaTime())")
        }
    }

    func land(_ flight: PromptFlight, drawingNow: Bool = true) {
        guard let index = flights.firstIndex(where: { $0 === flight }) else { return }
        flight.expiry?.cancel()
        flights.remove(at: index)
        // The real bubble and its copy swap in one frame. Shown together, their
        // translucent tints stack into a flash of brighter colour; with the copy
        // gone first, the bubble would blink out. Laying out now draws the real
        // bubble in the same commit that removes the copy.
        if drawingNow { showRow() }
        Self.withoutAnimation { flight.layer.removeFromSuperlayer() }
    }

    private typealias RenderedPart = (image: CGImage, size: CGSize, scale: CGFloat)

    private func render(_ part: some View, width: CGFloat) -> RenderedPart? {
        guard width > 0 else { return nil }
        let renderer = ImageRenderer(content: styled(part).environment(\.skillNames, skillNames))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = displayScale
        guard let image = renderer.cgImage else { return nil }
        let size = CGSize(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
        return (image, size, renderer.scale)
    }

    private static func withoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    #if DEBUG
    /// `DIFFS_DEBUG_SLOWMO=10` plays the send ten times slower, to check it by eye.
    static let speed = 1 / (Float(ProcessInfo.processInfo.environment["DIFFS_DEBUG_SLOWMO"] ?? "") ?? 1)
    #else
    static let speed: Float = 1
    #endif
}

/// One prompt's flight. It outlives the pending row being replaced by the
/// transcript's message, which then waits under the copy instead.
@MainActor
final class PromptFlight {
    /// The transcript keeps this row ID even if the host changes the message ID.
    let rowID: String
    let layer = CALayer()
    #if os(iOS)
    var panel: UIView?
    #else
    var panel: NSView?
    #endif
    var awaitsRoom = true
    var laidOut: CGRect?
    var expiry: Task<Void, Never>?

    init(rowID: String, destination: CGPoint) {
        self.rowID = rowID
        layer.position = destination
    }
}

/// Capture the actual thumbnail position, including horizontal scrolling.
struct PromptImageSource: ViewModifier {
    @Environment(PromptFlights.self) private var flights: PromptFlights?
    let index: Int

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            flights?.imageFrames[index] = frame
        }
    }
}

/// Hides the whole prompt while its copy flies in, and reports where it
/// lands. The bubble's views are the same with or without a flight, so
/// landing never rebuilds it.
struct PromptFlightTarget: ViewModifier {
    @Environment(PromptFlights.self) private var flights: PromptFlights?
    let rowID: String?

    func body(content: Content) -> some View {
        let flight = rowID.flatMap { flights?.flight(for: $0) }
        content
            .opacity(flight == nil ? 1 : 0)
            // Its copy covers it, so it shows and hides at once.
            .animation(nil, value: flight == nil)
            .background {
                // Measured only while it flies, as a frame in the window
                // changes with every scrolled frame.
                if let flight, let flights {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            flights.noteDestination(flight, frame: frame)
                        }
                }
            }
    }
}
