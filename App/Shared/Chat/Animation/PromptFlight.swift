import QuartzCore
import SwiftUI

/// One copy of each outgoing prompt moves independently of the live composer.
/// The render server runs the animation while the app lays out the new rows.
/// UIKit and AppKit supply the snapshots, scroll handling and timeline overlay.
@MainActor
@Observable
final class PromptFlights {
    private(set) var flights: [PromptFlight] = []
    /// Prompts waiting for dictation, by row. Each keeps showing what was sent
    /// until `reveal` opens its bubble around the transcript.
    var held: [String: HeldPrompt] = [:]
    /// A send can wait for dictation or an edit while the screen changes chats.
    @ObservationIgnored var visibleTask: TaskRef?
    @ObservationIgnored var editorFrame = CGRect.zero
    /// The composer's thumbnails in send order, including originals when editing.
    @ObservationIgnored var imageFrames: [Int: CGRect] = [:]
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored var skillNames: Set<String> = []
    @ObservationIgnored var promptPreviewLines = EnvironmentValues().promptPreviewLines
    @ObservationIgnored var rowWidth: CGFloat = 0
    @ObservationIgnored weak var overlay: FlightOverlayView?
    @ObservationIgnored var snapshot: TimelineSnapshot?
    @ObservationIgnored private var sentAt: CFTimeInterval = 0

    #if os(iOS)
    @ObservationIgnored var dynamicTypeSize: DynamicTypeSize = .large
    @ObservationIgnored var colorScheme: ColorScheme = .light
    @ObservationIgnored weak var timelineObserver: EnclosingScrollViewObserverView?
    var scrollView: UIScrollView? { timelineObserver?.resolvedScrollView }
    @ObservationIgnored weak var timelineEnd: UIView?
    @ObservationIgnored var room: Task<Void, Never>?
    @ObservationIgnored var awaitsRoomScroll = false
    #else
    @ObservationIgnored var fontSize: CGFloat = 13
    @ObservationIgnored weak var scrollView: NSScrollView?
    @ObservationIgnored var rowsMaxX: CGFloat = 0
    @ObservationIgnored var timelineTop: CGFloat = 0
    @ObservationIgnored var room: Room?
    @ObservationIgnored var roomDeadline: Task<Void, Never>?
    #endif

    /// A scroll for a sent prompt jumps to its destination while its snapshot slides.
    var isSending: Bool { CACurrentMediaTime() - sentAt < 0.65 }

    func willSend() {
        sentAt = reduceMotion ? 0 : CACurrentMediaTime()
        snapshot = reduceMotion ? nil : snapshotTimeline()
    }

    /// How long the timeline takes to make room for a sent prompt, near
    /// enough for what waits on it.
    static let slideDuration: TimeInterval = 0.28

    /// The transcript moves out of the way on a spring without bounce, and
    /// settles before the prompt does, as in Messages.
    func slide(from offset: CGFloat) -> CASpringAnimation {
        let slide = CASpringAnimation(perceptualDuration: Self.slideDuration, bounce: 0)
        slide.keyPath = "transform.translation.y"
        slide.isAdditive = true
        slide.fromValue = offset
        slide.toValue = 0
        slide.duration = slide.settlingDuration
        slide.speed = Self.speed
        return slide
    }

    /// Every part of the prompt's copy, its rise, width, height, corners and
    /// text, moves on this one spring, so the text and its bubble stay
    /// together. Measured from Messages' send.
    static let response: CGFloat = 0.46
    nonisolated static let bounce: CGFloat = 0.25
    /// The bubble takes its shape a moment before it rises, as in Messages.
    static let liftDelay: CFTimeInterval = 0.05
    /// How long the composer's picture shows before its letters swap for the
    /// bubble's, on one frame.
    private static let swapDelay: CFTimeInterval = 0.04

    /// The copy heads for the top of the timeline at once. Its images and
    /// text start at their own positions and share one landing and handoff.
    /// A prompt without text yet, such as dictation still being transcribed,
    /// flies its bubble's `placeholder`.
    func begin(_ promptID: PendingPrompt.ID, text: String, images: [Data], placeholder: String? = nil) {
        let isPlaceholder = text.isEmpty && placeholder != nil
        let text = isPlaceholder ? placeholder ?? "" : text
        defer { imageFrames.removeAll() }
        let source = editorFrame
        guard !reduceMotion, rowWidth > 0, !source.isEmpty, let overlay = overlayView(),
              let destination = heldDestination() else { return }
        // Even hardware-keyboard repeats keep only a few copies.
        if flights.count >= 8, let oldest = flights.first { land(oldest) }
        // Register before drawing. Rendering the copy can lay out the row,
        // which needs to know it's already flying to stay hidden.
        let flight = PromptFlight(rowID: PendingPrompt.timelineID(promptID), destination: destination)
        flights.append(flight)
        // Capture the visible draft before rendering the row can clear it.
        if !text.isEmpty { flight.panel = snapshotPanel(source, in: overlay) }
        let layer = flight.layer
        beginLanding(flight)
        defer { CATransaction.commit() }

        let spacing = PromptImageThumbnail.spacing
        let available = rowWidth - CGFloat(images.count - 1) * spacing
        let side = images.isEmpty ? 0 : min(PromptImageThumbnail.defaultSize, available / CGFloat(images.count))
        if !text.isEmpty {
            let bubble = PromptBubble(
                text: text, accent: Color("AccentColor"), showsBackground: flight.panel == nil, isPlaceholder: isPlaceholder)
            let width = rowWidth - UserMessageView.bubbleInset
            let top = images.isEmpty ? 0 : side + UserMessageView.imageGap
            guard let (image, anchoredBottom) = renderBubble(
                bubble, width: width, editorHeight: source.height, timelineTop: timelineTopEdge(destination)
            ) else {
                return land(flight)
            }
            // Aim both parts at the held lines before either starts moving.
            if let anchoredBottom {
                let height = top + image.size.height
                flight.copyHeight = height
                layer.position.y = anchoredBottom - height
            }
            fly(image, in: layer, from: source, to: CGPoint(x: 0, y: top), panel: flight.panel?.layer)
        }
        for (index, data) in images.enumerated() {
            let distance = CGFloat(images.count - index - 1) * (side + spacing)
            let frame = imageFrames[index] ?? CGRect(origin: source.origin, size: CGSize(width: side, height: side))
            guard let image = render(PromptImageThumbnail(data: data), width: side) else { return land(flight) }
            fly(image, in: layer, from: frame, to: CGPoint(x: -distance, y: 0))
        }
        show(flight, in: overlay)
        expire(flight)
    }

    /// All of a copy's parts share the same start time and hand off in one
    /// frame. The caller commits the transaction once it has added them.
    private func beginLanding(_ flight: PromptFlight) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak flight] in
            MainActor.assumeIsolated {
                guard let self, let flight else { return }
                self.land(flight)
            }
        }
    }

    /// A row that never lays out shows anyway.
    private func expire(_ flight: PromptFlight) {
        flight.expiry = Task { [weak self, weak flight] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let flight else { return }
            land(flight)
        }
    }

    private func timelineTopEdge(_ held: CGPoint) -> CGFloat {
        #if os(iOS)
        held.y - TimelineAnchorSpace.topMargin
        #else
        timelineTop
        #endif
    }

    func flight(for rowID: String) -> PromptFlight? {
        flights.first { $0.rowID == rowID }
    }

    /// Keep the initial target until the scroll lands. A frame measured
    /// before that can pull the copy back down to the old scroll position.
    /// A clipped copy shares the row's bottom edge.
    func noteDestination(_ flight: PromptFlight, frame: CGRect) {
        guard !flight.awaitsRoom, flights.contains(where: { $0 === flight }), frame.width > 0 else { return }
        let y = flight.copyHeight.map { frame.maxY - $0 } ?? frame.minY
        let target = CGPoint(x: frame.maxX, y: y)
        let previous = flight.layer.position
        if target != previous {
            retarget(flight, by: CGPoint(x: target.x - previous.x, y: target.y - previous.y))
        }
    }

    /// Lift the visible draft before narrowing it to the message width.
    private func fly(_ image: RenderedPart, in container: CALayer, from source: CGRect, to target: CGPoint, panel: CALayer? = nil) {
        let layer = CALayer()
        layer.bounds = CGRect(origin: .zero, size: image.size)
        // Keep the top edge in step with the attachments as the panel shrinks.
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        layer.position = target
        container.addSublayer(layer)

        let lift = spring("transform.translation.y", from: source.minY - container.position.y - target.y, to: 0,
                          delay: Self.liftDelay)
        lift.isAdditive = true
        let resize = spring("bounds.size", from: source.size, to: image.size)
        var animations: [CAAnimation] = [
            lift,
            spring("position.x", from: source.maxX - container.position.x, to: target.x),
            resize
        ]
        if let panel {
            morph(panel, into: image, on: layer)
            // Keep earlier messages from showing through the moving text
            // until the timeline has slid out of its way.
            let backdrop = CABasicAnimation(keyPath: "backgroundColor")
            backdrop.fromValue = flightBackground
            backdrop.toValue = CGColor(gray: 0, alpha: 0)
            backdrop.duration = Self.slideDuration
            backdrop.timingFunction = CAMediaTimingFunction(name: .easeIn)
            animations.append(backdrop)
            animations.append(spring("cornerRadius", from: ComposerBarLayout.cornerRadius, to: layer.cornerRadius))
        } else {
            layer.contents = image.image
            layer.contentsScale = image.scale
        }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = max(lift.duration + Self.liftDelay, resize.duration)
        group.speed = Self.speed
        layer.add(group, forKey: "flight")
    }

    /// The tint fills the changing bounds. The letters keep their natural
    /// size and move from the editor's insets to the bubble's.
    private func morph(_ panel: CALayer, into image: RenderedPart, on layer: CALayer) {
        fillBubble(layer)

        let text = CALayer()
        text.contents = image.image
        text.contentsScale = image.scale
        text.frame = layer.bounds
        layer.addSublayer(text)
        // Reveal any extra lines above the editor as the panel grows. Keep
        // the last line in step with the spring changing the panel's bounds.
        var inset = textOffset(for: panel.bounds.size)
        inset.y += min(0, panel.bounds.height - image.size.height)
        let adjust = spring("position", from: inset, to: CGPoint.zero)
        adjust.isAdditive = true

        panel.frame.origin = .zero
        layer.addSublayer(panel)
        panel.opacity = 0
        // Swap on one frame. A crossfade doubles the letters when text rewraps.
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.duration = Self.swapDelay
        hold.fromValue = 1
        hold.toValue = 1
        hold.speed = Self.speed
        panel.add(hold, forKey: "panel")
        hold.speed = 1
        hold.fromValue = 0
        hold.toValue = 0
        let reveal = CAAnimationGroup()
        reveal.animations = [hold, adjust]
        reveal.duration = max(Self.swapDelay, adjust.duration)
        reveal.speed = Self.speed
        text.add(reveal, forKey: "text")
    }

    func fillBubble(_ layer: CALayer) {
        layer.contents = render(Rectangle().fill(Color("AccentColor").quinary).frame(height: 1), width: 1)?.image
        layer.masksToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = PromptBubble.cornerRadius
    }

    func spring(
        _ keyPath: String, from: Any, to: Any, delay: CFTimeInterval = 0, bounce: CGFloat = PromptFlights.bounce
    ) -> CASpringAnimation {
        let animation = CASpringAnimation(perceptualDuration: Self.response, bounce: bounce)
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
        // A send that needed no scroll never consumed its timeline snapshot.
        if flights.isEmpty { snapshot = nil }
        // The real bubble and its copy swap in one frame. Shown together, their
        // translucent tints stack into a flash of brighter colour; with the copy
        // gone first, the bubble would blink out. Laying out now draws the real
        // bubble in the same commit that removes the copy.
        if drawingNow { showRow() }
        Self.withoutAnimation { flight.layer.removeFromSuperlayer() }
        // Its dictation was ready before it landed.
        if drawingNow, let transcript = held[flight.rowID]?.transcript { reveal(transcript, in: flight.rowID) }
    }

    /// Keeps showing `text`, or the placeholder, in a prompt sent with
    /// dictation until its transcript is revealed.
    func hold(_ promptID: PendingPrompt.ID, text: String) {
        guard !reduceMotion else { return }
        held[PendingPrompt.timelineID(promptID)] = HeldPrompt(text: text)
    }

    /// Call once the prompt itself has its text.
    func reveal(_ text: String, of promptID: PendingPrompt.ID) {
        reveal(PromptReference.files(in: text).text, in: PendingPrompt.timelineID(promptID))
    }

    /// Lets go of a prompt whose dictation failed.
    func release(_ promptID: PendingPrompt.ID) {
        let rowID = PendingPrompt.timelineID(promptID)
        if held[rowID] != nil { held[rowID] = nil }
    }

    /// Opens a held prompt's bubble in place around its whole text.
    ///
    /// The row takes its final size at once, so the timeline never lays out
    /// or scrolls mid-animation, while a copy grows over it. The lines stay
    /// where they'll rest as the bubble opens around them: down from a prompt
    /// at the top of the timeline, and for one with more lines than are held
    /// there, also up past the toolbar.
    func reveal(_ text: String, in rowID: String) {
        guard let prompt = held[rowID] else { return }
        // One still flying in opens once it lands.
        guard flight(for: rowID) == nil else { return prompt.transcript = text }
        let growth = growth(of: prompt, into: text)
        held[rowID] = nil
        guard let growth, let overlay = overlayView() else { return }

        let flight = PromptFlight(rowID: rowID, destination: growth.destination)
        flight.copyHeight = growth.isClipped ? growth.top + growth.final.size.height : nil
        if let footerTop = prompt.footerTop {
            let bottom = growth.destination.y + growth.top + growth.final.size.height
            flight.footerShift = bottom + ChatMessageSpacing.standard - footerTop
        }
        if growth.top > 1 {
            // Images and files above the bubble move with it.
            let frame = CGRect(x: prompt.frame.minX, y: prompt.frame.minY, width: prompt.frame.width, height: growth.top)
            flight.panel = snapshotPanel(frame, in: overlay)
        }
        flights.append(flight)

        beginLanding(flight)
        defer { CATransaction.commit() }
        if let header = flight.panel?.layer {
            header.anchorPoint = CGPoint(x: 1, y: 0)
            header.position = .zero
            flight.layer.addSublayer(header)
            let rise = spring("transform.translation.y", from: prompt.frame.minY - growth.destination.y, to: 0, bounce: 0)
            rise.speed = Self.speed
            header.add(rise, forKey: "grow")
        }
        grow(growth, in: flight.layer)
        show(flight, in: overlay)
        expire(flight)
        // Hide the row in the same frame as its copy shows.
        showRow()
    }

    private struct Growth {
        let initial: RenderedPart
        let final: RenderedPart
        /// The bubble as it shows now, in the window.
        let source: CGRect
        let destination: CGPoint
        /// The height of the images and files above the bubble.
        let top: CGFloat
        /// Whether `final` leaves out lines far above the screen.
        let isClipped: Bool
    }

    /// Nil when the text just shows, as when the prompt is scrolled out of view.
    private func growth(of prompt: HeldPrompt, into text: String) -> Growth? {
        let frame = prompt.frame
        guard !reduceMotion, !text.isEmpty, text != prompt.text, !frame.isEmpty, let held = heldDestination() else { return nil }
        let accent = Color("AccentColor")
        let width = rowWidth - UserMessageView.bubbleInset
        let edge = timelineTopEdge(held)
        let bubble = PromptBubble(
            text: prompt.text.isEmpty ? PromptBubble.dictationPlaceholder : prompt.text,
            accent: accent, showsBackground: false, isPlaceholder: prompt.text.isEmpty)
        guard let (initial, initialBottom) = renderBubble(bubble, width: width, editorHeight: 0, timelineTop: edge) else { return nil }
        // A reader who scrolled away from the held prompt keeps their place,
        // and its bubble only grows down.
        let isHeld = abs(frame.maxY - (initialBottom ?? held.y + frame.height)) < 2
        guard isHeld || (frame.minY >= edge && frame.maxY <= editorFrame.minY) else { return nil }

        let whole = PromptBubble(text: text, accent: accent, showsBackground: false)
        let final: RenderedPart
        var finalBottom: CGFloat?
        if isHeld {
            guard let part = renderBubble(whole, width: width, editorHeight: initial.size.height, timelineTop: edge) else { return nil }
            (final, finalBottom) = part
        } else {
            guard let part = render(whole, width: width) else { return nil }
            final = part
        }
        let source = CGRect(x: frame.maxX - initial.size.width, y: frame.maxY - initial.size.height,
                            width: initial.size.width, height: initial.size.height)
        let top = initialBottom == nil ? max(0, frame.height - initial.size.height) : 0
        let y = finalBottom.map { $0 - top - final.size.height } ?? frame.minY
        return Growth(initial: initial, final: final, source: source, destination: CGPoint(x: frame.maxX, y: y),
                      top: top, isClipped: finalBottom != nil)
    }

    private func grow(_ growth: Growth, in container: CALayer) {
        let layer = CALayer()
        layer.bounds = CGRect(origin: .zero, size: growth.final.size)
        layer.anchorPoint = CGPoint(x: 1, y: 0)
        layer.position = CGPoint(x: 0, y: growth.top)
        fillBubble(layer)
        container.addSublayer(layer)

        // Nothing bounces: text in place would shake with its bubble.
        let distance = growth.source.minY - growth.destination.y - growth.top
        let lift = spring("transform.translation.y", from: distance, to: 0, bounce: 0)
        let resize = spring("bounds.size", from: growth.source.size, to: growth.final.size, bounce: 0)
        for animation in [lift, resize] {
            animation.speed = Self.speed
            layer.add(animation, forKey: animation.keyPath)
        }

        // The old words give way to the new ones in the same place. Both
        // offset the bubble's rise to hold still on screen.
        for (part, y, isFinal) in [(growth.initial, distance, false), (growth.final, 0, true)] {
            let text = CALayer()
            text.contents = part.image
            text.contentsScale = part.scale
            text.frame = CGRect(origin: CGPoint(x: 0, y: y), size: part.size)
            text.opacity = isFinal ? 1 : 0
            layer.addSublayer(text)
            let hold = spring("transform.translation.y", from: -distance, to: 0, bounce: 0)
            hold.speed = Self.speed
            text.add(hold, forKey: "hold")
            // The new words wait for the old to mostly clear, so they don't mix.
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = isFinal ? [0, 0, 1] : [1, 0, 0]
            fade.keyTimes = [0, 0.35, 1]
            fade.duration = 0.25
            fade.speed = Self.speed
            text.add(fade, forKey: "fade")
        }
    }

    private typealias RenderedPart = (image: CGImage, size: CGSize, scale: CGFloat)

    /// Bound the bitmap even for a very tall paste. Use the same bottom edge
    /// for sizing and positioning so the copy matches the row at handoff.
    private func renderBubble(
        _ bubble: PromptBubble, width: CGFloat, editorHeight: CGFloat, timelineTop: CGFloat
    ) -> (RenderedPart, CGFloat?)? {
        guard width > 0 else { return nil }
        let limited = renderer(for: bubble.lineLimit(TimelineAnchorSpace.heldLines), width: width)
        // When the timeline holds the whole preview, this is already the final copy.
        if promptPreviewLines <= TimelineAnchorSpace.heldLines {
            return renderedPart(limited).map { ($0, nil) }
        }

        var heldHeight: CGFloat = 0
        limited.render { size, _ in heldHeight = size.height }
        guard heldHeight > 0 else { return nil }
        let bottom = timelineTop + heldHeight - PromptBubble.verticalInset
        let limit = TimelineAnchorSpace.flightHeightLimit(
            editorHeight: editorHeight, bubbleBottom: bottom, cornerRadius: PromptBubble.cornerRadius
        )
        let copy = bubble.fixedSize(horizontal: false, vertical: true)
            .frame(maxHeight: limit, alignment: .bottom)
            .clipped()
        let full = renderer(for: copy, width: width)
        guard let image = renderedPart(full) else { return nil }
        return (image, image.size.height > heldHeight + 0.5 ? bottom : nil)
    }

    private func renderer(for part: some View, width: CGFloat) -> ImageRenderer<some View> {
        let renderer = ImageRenderer(content: styled(part)
            .environment(\.skillNames, skillNames)
            .environment(\.promptPreviewLines, promptPreviewLines))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = displayScale
        return renderer
    }

    private func render(_ part: some View, width: CGFloat) -> RenderedPart? {
        guard width > 0 else { return nil }
        return renderedPart(renderer(for: part, width: width))
    }

    private func renderedPart(_ renderer: ImageRenderer<some View>) -> RenderedPart? {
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
    var copyHeight: CGFloat?
    var awaitsRoom = true
    /// How far a bubble growing in place pushes down what follows it.
    var footerShift: CGFloat?
    var expiry: Task<Void, Never>?

    init(rowID: String, destination: CGPoint) {
        self.rowID = rowID
        layer.position = destination
    }
}

/// A sent prompt whose dictation is still being transcribed.
@MainActor
final class HeldPrompt {
    /// What its bubble shows meanwhile: the draft around the dictation, or
    /// the placeholder if empty.
    let text: String
    /// Its row in the window.
    var frame = CGRect.zero
    /// The top of the agent's status below it, in the window.
    var footerTop: CGFloat?
    /// The whole text, once it's ready.
    var transcript: String?

    init(text: String) { self.text = text }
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
        let held = rowID.flatMap { flights?.held[$0] }
        content
            .opacity(flight == nil ? 1 : 0)
            // Its copy covers it, so it shows and hides at once.
            .animation(nil, value: flight == nil)
            .background {
                // Measured only while it flies or waits for dictation, as a
                // frame in the window changes with every scrolled frame.
                if let flight, let flights {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                            flights.noteDestination(flight, frame: frame)
                        }
                }
                if let held {
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { held.frame = $0 }
                }
            }
    }
}
