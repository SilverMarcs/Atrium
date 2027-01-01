import QuartzCore
import SwiftUI

#if os(iOS)
typealias PlatformView = UIView
#else
typealias PlatformView = NSView
#endif

/// The agent's status as it was, with the view that keeps its layer, if any.
struct StatusPicture {
    let layer: CALayer
    var view: PlatformView?
}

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
    @ObservationIgnored weak var anchorSpace: TimelineAnchorSpace?
    /// The reader scrolled away from where the timeline would rest.
    @ObservationIgnored var isReading: () -> Bool = { false }
    /// The agent's status below the newest message.
    @ObservationIgnored var footer: ConversationTurns.Footer?
    /// The gap between the newest message and a prompt sent now.
    @ObservationIgnored var endGap: CGFloat = 0
    /// Where the newest prompt went.
    @ObservationIgnored private(set) var placement = Placement.top
    /// The newest prompt's row, as measured to place it: its images and files,
    /// the bubble and the caption below, each with its gap.
    @ObservationIgnored private var rowHeight: (attachments: CGFloat, bubble: CGFloat, caption: CGFloat) = (0, 0, 0)
    /// The composer as it was when the newest prompt was sent.
    @ObservationIgnored private var draftPanel: PlatformView?
    /// A dictated follow-up whose text left too little room for a reply. The
    /// timeline then holds it at the top.
    private(set) var promotedID: String?

    @ObservationIgnored weak var timelineEnd: PlatformView?
    /// Behind the agent's status, with its frame.
    @ObservationIgnored weak var statusMarker: PlatformView?
    /// The status as it was before the newest prompt went to the top.
    @ObservationIgnored private var status: (picture: StatusPicture, frame: CGRect)?

    #if os(iOS)
    @ObservationIgnored var dynamicTypeSize: DynamicTypeSize = .large
    @ObservationIgnored var colorScheme: ColorScheme = .light
    @ObservationIgnored weak var timelineObserver: EnclosingScrollViewObserverView?
    var scrollView: UIScrollView? { timelineObserver?.resolvedScrollView }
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

    enum Placement {
        /// Held at the top of the timeline, with the whole view for its reply.
        case top
        /// Right below what's there, which doesn't move. `y` is in the window.
        /// `anchors` when that first needed a prompt to hold the timeline by.
        case space(y: CGFloat, anchors: Bool)
        /// At the end, scrolled into view: dictation without room of its own,
        /// until its text says where it goes.
        case end(y: CGFloat)
    }

    /// Where the next prompt would go once the keyboard is gone.
    struct TimelineEnd {
        /// The line prompts are held at, in the window.
        let top: CGFloat
        /// The next prompt's top, below that line.
        let y: CGFloat
        /// Where that is with the timeline scrolled to its end.
        let yAtBottom: CGFloat
        /// The resting viewport.
        let height: CGFloat
        /// How far the timeline moves down as the keyboard goes.
        let overscroll: CGFloat
        /// The whole chat fits in the view.
        let fits: Bool
    }

    /// Call before the prompt joins the timeline, which lays it out where
    /// this decides.
    /// - Parameters:
    ///   - preparing: Work it waits for, which its caption tells.
    ///   - replacesMessage: An edit, whose turn starts over.
    func willSend(
        _ promptID: PendingPrompt.ID, text: String, images: Int, files: [String],
        preparing: PendingPrompt.Preparation?, replacesMessage: Bool
    ) {
        let isDictated = preparing == .transcribing
        sentAt = reduceMotion ? 0 : CACurrentMediaTime()
        snapshot = reduceMotion ? nil : snapshotTimeline()
        status = nil
        // Measuring the prompt can already clear the composer.
        draftPanel = reduceMotion || (text.isEmpty && !isDictated) ? nil : overlayView().flatMap { snapshotPanel(editorFrame, in: $0) }
        let bubble = text.isEmpty && !isDictated ? 0 : bubbleHeight(of: text)
        let attachments = [images > 0 ? imageSide(images) : 0, files.isEmpty ? 0 : height(of: PromptFileChips(paths: files, isFromAgent: false))].filter { $0 > 0 }
        let gaps = attachments.count - (bubble > 0 ? 0 : 1)
        rowHeight = (attachments.reduce(0, +) + CGFloat(max(0, gaps)) * UserMessageView.imageGap, bubble,
                     preparing?.caption.map { height(of: Text($0).font(.caption)) + PendingPromptFooter.gap } ?? 0)
        placement = replacesMessage ? .top : place(PendingPrompt.timelineID(promptID), isDictated: isDictated)
        if case .space = placement { snapshot = nil } else { status = snapshotStatus() }
    }

    /// The status slides below a prompt that moves the timeline, rather than
    /// along with the messages above it.
    private func snapshotStatus() -> (picture: StatusPicture, frame: CGRect)? {
        guard !reduceMotion, flights.isEmpty, let overlay = overlayView(), let held = heldDestination(),
              let frame = statusFrame(in: overlay), frame.minY >= timelineTopEdge(held), frame.maxY <= editorFrame.minY,
              let picture = statusPicture(frame, in: overlay) else { return nil }
        #if os(iOS)
        snapshot?.endsAtPrompt = true
        #endif
        return (picture, frame)
    }

    private func statusFrame(in overlay: FlightOverlayView) -> CGRect? {
        guard let statusMarker, statusMarker.window != nil, !statusMarker.bounds.isEmpty else { return nil }
        return overlay.convert(statusMarker.bounds, from: statusMarker)
    }

    /// Moves the status from where it was to below the prompt, whose row will
    /// end at `bottom`, where the live one then takes over.
    private func moveStatus(with flight: PromptFlight, below bottom: CGFloat) {
        guard let (picture, frame) = status.take() else { return }
        let layer = picture.layer
        let y = bottom + ChatMessageSpacing.standard
        layer.anchorPoint = .zero
        layer.position = CGPoint(x: frame.minX, y: y)
        let slide = spring("transform.translation.y", from: frame.minY - y, to: 0, bounce: 0)
        slide.speed = Self.speed
        layer.add(slide, forKey: "slide")
        // Stays until the live one has faded in over it, so neither blinks.
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 1
        hold.toValue = 1
        hold.duration = Self.statusHandoff + Self.statusFade + 0.05
        hold.speed = Self.speed
        layer.opacity = 0
        layer.add(hold, forKey: "hold")
        flight.layer.superlayer?.insertSublayer(layer, below: flight.layer)
        flight.status = picture
    }

    /// When the live status takes over from its sliding picture.
    static let statusHandoff: TimeInterval = 0.42
    static let statusFade: TimeInterval = 0.15

    private func place(_ rowID: String, isDictated: Bool) -> Placement {
        // An empty chat's first prompt, with no gap above it, is at the top either way.
        guard let anchorSpace, endGap > 0, let end = timelineEndAtRest() else { return .top }
        let height = rowHeight.attachments + rowHeight.bubble + rowHeight.caption
        // Dictation needs room for just the agent's status below it.
        let statusRoom = ChatMessageSpacing.standard + self.height(of: Text(verbatim: "A"))
        let room = end.height - end.y - height
        let anchors = anchorSpace.anchorID == nil
        if !anchors || (end.fits && anchorSpace.firstPromptID != nil),
           room >= (isDictated ? statusRoom : TimelineAnchorSpace.replyRoom(in: end.height)) {
            if anchors { anchorSpace.holdFirstPromptInPlace() }
            anchorSpace.followUps.insert(rowID)
            return .space(y: end.top + end.y, anchors: anchors)
        }
        guard isDictated else { return .top }
        anchorSpace.followUps.insert(rowID)
        return .end(y: end.top + min(end.yAtBottom, end.height - height - statusRoom))
    }

    private func bubbleHeight(of text: String) -> CGFloat {
        height(of: PromptBubble(text: text.isEmpty ? PromptBubble.dictationPlaceholder : text, isPlaceholder: text.isEmpty))
    }

    /// Measures a part as wide as a bubble can be, without drawing it.
    private func height(of part: some View) -> CGFloat {
        height(of: renderer(for: part, width: rowWidth - UserMessageView.bubbleInset))
    }

    private func height(of renderer: ImageRenderer<some View>) -> CGFloat {
        var height: CGFloat = 0
        renderer.render { size, _ in height = size.height }
        return height
    }

    private func imageSide(_ count: Int) -> CGFloat {
        min(PromptImageThumbnail.defaultSize, (rowWidth - CGFloat(count - 1) * PromptImageThumbnail.spacing) / CGFloat(count))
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

    /// The copy heads for its place in the timeline at once. Its images and
    /// text start at their own positions and share one landing and handoff.
    /// A prompt without text yet, such as dictation still being transcribed,
    /// flies its bubble's `placeholder`.
    func begin(_ promptID: PendingPrompt.ID, text: String, images: [Data], placeholder: String? = nil) {
        let isPlaceholder = text.isEmpty && placeholder != nil
        let text = isPlaceholder ? placeholder ?? "" : text
        defer { imageFrames.removeAll() }
        let source = editorFrame
        guard !reduceMotion, rowWidth > 0, !source.isEmpty, let overlay = overlayView(),
              var destination = heldDestination() else { return }
        switch placement {
        case .top: break
        case .space(let y, _), .end(let y): destination.y = y
        }
        // Even hardware-keyboard repeats keep only a few copies.
        if flights.count >= 8, let oldest = flights.first { land(oldest) }
        // Register before drawing. Rendering the copy can lay out the row,
        // which needs to know it's already flying to stay hidden.
        let flight = PromptFlight(rowID: PendingPrompt.timelineID(promptID), destination: destination)
        flights.append(flight)
        flight.panel = draftPanel.take()
        let layer = flight.layer
        beginLanding(flight)
        defer { CATransaction.commit() }

        let spacing = PromptImageThumbnail.spacing
        let side = images.isEmpty ? 0 : imageSide(images.count)
        if case .space = placement, footer != nil {
            // The status below moves down to make room.
            flight.footerShift = endGap + rowHeight.attachments + rowHeight.bubble + rowHeight.caption
        }
        var bottom = layer.position.y + rowHeight.attachments + rowHeight.bubble
        if !text.isEmpty {
            let bubble = PromptBubble(
                text: text, accent: Color("AccentColor"), showsBackground: flight.panel == nil, isPlaceholder: isPlaceholder)
            let width = rowWidth - UserMessageView.bubbleInset
            let top = rowHeight.attachments
            // Only a prompt held at the top can have lines above the screen.
            let rendered = if case .top = placement {
                renderBubble(bubble, width: width, editorHeight: source.height, timelineTop: timelineTopEdge(destination))
            } else {
                render(bubble, width: width).map { ($0, CGFloat?.none) }
            }
            guard let (image, anchoredBottom) = rendered else { return land(flight) }
            // Aim both parts at the held lines before either starts moving.
            if let anchoredBottom {
                let height = top + image.size.height
                flight.copyHeight = height
                layer.position.y = anchoredBottom - height
                bottom = anchoredBottom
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
        moveStatus(with: flight, below: bottom + rowHeight.caption)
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
        flight.rowFrame = frame
        guard !flight.awaitsRoom, flights.contains(where: { $0 === flight }), frame.width > 0 else { return }
        let y = flight.copyHeight.map { frame.maxY - $0 } ?? frame.minY
        let target = CGPoint(x: frame.maxX, y: y)
        let previous = flight.layer.position
        if target != previous {
            retarget(flight.layer, by: CGPoint(x: target.x - previous.x, y: target.y - previous.y))
        }
    }

    /// The scroll for a prompt landed. Its row may not move again, so catch up
    /// with where it is.
    func followRow(_ flight: PromptFlight) {
        flight.awaitsRoom = false
        if let frame = flight.rowFrame { noteDestination(flight, frame: frame) }
        if let layer = flight.status?.layer, let overlay, let frame = statusFrame(in: overlay),
           abs(frame.minY - layer.position.y) > 0.5 {
            retarget(layer, by: CGPoint(x: 0, y: frame.minY - layer.position.y))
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
    private func retarget(_ layer: CALayer, by delta: CGPoint) {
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
        Self.withoutAnimation {
            flight.layer.removeFromSuperlayer()
            flight.status?.layer.removeFromSuperlayer()
        }
        // Its dictation was ready before it landed.
        if drawingNow, let transcript = held[flight.rowID]?.transcript { reveal(transcript, in: flight.rowID) }
    }

    /// Keeps showing `text`, or the placeholder, in a prompt sent with
    /// dictation until its transcript is revealed.
    func hold(_ promptID: PendingPrompt.ID, text: String) {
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
        let moves = movesToTop(prompt, into: text, in: rowID)
        // The status moves below with a bubble that grows in place. It comes
        // back once one that moves has nearly landed.
        if moves {
            sentAt = reduceMotion ? 0 : CACurrentMediaTime()
            snapshot = reduceMotion ? nil : snapshotTimeline(upTo: prompt.frame.minY)
            status = snapshotStatus()
        }
        let growth = growth(of: prompt, into: text, movingToTop: moves)
        let statusTop = footer == nil ? nil : overlayView().flatMap { statusFrame(in: $0)?.minY }
        held[rowID] = nil
        if moves {
            anchorSpace?.followUps.remove(rowID)
            anchorSpace?.anchorID = rowID
            promotedID = rowID
        }
        guard let growth, let overlay = overlayView() else { return }

        let flight = PromptFlight(rowID: rowID, destination: growth.destination)
        flight.copyHeight = growth.isClipped ? growth.top + growth.final.size.height : nil
        let bottom = growth.destination.y + growth.top + growth.final.size.height
        if !moves, let statusTop { flight.footerShift = bottom + ChatMessageSpacing.standard - statusTop }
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
        moveStatus(with: flight, below: bottom)
        expire(flight)
        // Hide the row in the same frame as its copy shows.
        showRow()
    }

    /// A follow-up's text decides whether it stays where its dictation
    /// waited, as sending it typed would have.
    private func movesToTop(_ prompt: HeldPrompt, into text: String, in rowID: String) -> Bool {
        guard let anchorSpace, anchorSpace.followUps.contains(rowID), !isReading(), !prompt.frame.isEmpty,
              let end = timelineEndAtRest() else { return false }
        let before = bubbleHeight(of: prompt.text)
        let after = bubbleHeight(of: text)
        let bottom = prompt.frame.maxY + end.overscroll - end.top + after - before
        return end.height - bottom < TimelineAnchorSpace.replyRoom(in: end.height)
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
        /// How far the lines start above where they'd be if they only moved
        /// along with the bubble's top.
        let textOffset: CGFloat
    }

    /// Nil when the text just shows, as when the prompt is scrolled out of view.
    private func growth(of prompt: HeldPrompt, into text: String, movingToTop moves: Bool) -> Growth? {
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
        let isHeld = moves || abs(frame.maxY - (initialBottom ?? held.y + frame.height)) < 2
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
        let top = initialBottom == nil || moves ? max(0, frame.height - initial.size.height) : 0
        let y = finalBottom.map { $0 - top - final.size.height } ?? (moves ? held.y : frame.minY)
        // Lines in place hold still on screen. Those moving keep their place
        // in the bubble, starting from the first that stays in view.
        let textOffset = moves ? max(0, held.y - y - top) : source.minY - y - top
        return Growth(initial: initial, final: final, source: source, destination: CGPoint(x: frame.maxX, y: y),
                      top: top, isClipped: finalBottom != nil, textOffset: textOffset)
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

        // The old words give way to the new ones in the same place.
        for (part, y, isFinal) in [(growth.initial, growth.textOffset, false), (growth.final, 0, true)] {
            let text = CALayer()
            text.contents = part.image
            text.contentsScale = part.scale
            text.frame = CGRect(origin: CGPoint(x: 0, y: y), size: part.size)
            text.opacity = isFinal ? 1 : 0
            layer.addSublayer(text)
            let hold = spring("transform.translation.y", from: -growth.textOffset, to: 0, bounce: 0)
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

    typealias RenderedPart = (image: CGImage, size: CGSize, scale: CGFloat)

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

        var heldHeight = height(of: limited)
        guard heldHeight > 0 else { return nil }
        // Text the preview shows in full takes its whole height even when limited.
        if height(of: renderer(for: bubble, width: width)) <= heldHeight + 0.5 {
            let lines = Array(repeating: "A", count: TimelineAnchorSpace.heldLines).joined(separator: "\n")
            heldHeight = min(heldHeight, height(of: renderer(for: PromptBubble(text: lines), width: width)))
        }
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

    func render(_ part: some View, width: CGFloat) -> RenderedPart? {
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
    var panel: PlatformView?
    /// The agent's status, sliding to below the prompt.
    var status: StatusPicture?
    var copyHeight: CGFloat?
    var awaitsRoom = true
    /// Its row in the window, once laid out.
    var rowFrame: CGRect?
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
