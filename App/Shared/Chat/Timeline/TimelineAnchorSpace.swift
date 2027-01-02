import SwiftUI

/// Holds the final lines of a sent prompt at the top of the timeline.
/// The turn from those lines down is at least as tall as the viewport
/// with the keyboard hidden. The reply fills the space below the prompt.
///
/// Sizing the turn for the viewport without the keyboard keeps the prompt
/// still as the keyboard comes and goes: the keyboard only covers or
/// uncovers blank space below the reply.
@MainActor
@Observable
final class TimelineAnchorSpace {
    /// The scroll target at the top of the latest turn.
    static let turnID = "latestTurn"
    /// The timeline's bottom scroll target, which follows the turn.
    static let bottomTargetHeight: CGFloat = 1

    nonisolated enum Space: Hashable { case row, text }
    #if os(macOS)
    nonisolated static let heldLines = 10
    nonisolated static let topMargin: CGFloat = 0
    #else
    nonisolated static let heldLines = 6
    nonisolated static let topMargin: CGFloat = 10
    #endif

    /// Keep the editor's visible text and everything that will show through the
    /// toolbar. A cropped copy must land with its continuous corners offscreen.
    static func flightHeightLimit(editorHeight: CGFloat, bubbleBottom: CGFloat, cornerRadius: CGFloat) -> CGFloat {
        max(editorHeight, bubbleBottom + 2 * cornerRadius)
    }

    /// The row that starts the latest turn once sent: a pending prompt's
    /// timeline ID, or a transcript message's ID.
    var anchorID: String? {
        didSet {
            if anchorID != oldValue {
                (promptOffset, holdsInPlace) = (0, false)
                #if os(iOS)
                followUpInset = 0
                #endif
            }
        }
    }
    #if os(iOS)
    /// Keep a working turn's follow-up where it cleared the open keyboard.
    private(set) var followUpInset: CGFloat = 0

    func holdFollowUp(_ id: String, inset: CGFloat) {
        anchorID = id
        followUpInset = inset
        holdsInPlace = true
        promptOffset = 0
    }
    #endif

    /// Prompts sent into the space left below the held turn, by row. They
    /// leave the timeline where it is rather than being held at the top.
    var followUps: Set<String> = []
    /// The chat's first message, if it's a prompt. It can hold a chat short
    /// enough to fit in the view in place for a follow-up.
    @ObservationIgnored var firstPromptID: String?

    /// The anchored prompt was already in view, so all its lines stay there.
    @ObservationIgnored private var holdsInPlace = false

    func holdFirstPromptInPlace() {
        anchorID = firstPromptID
        holdsInPlace = true
    }

    /// A prompt stays in the space below the turn only if this much is left
    /// for its reply.
    static func replyRoom(in viewport: CGFloat) -> CGFloat { max(200, viewport / 3) }

    /// Whether the full prompt fits here with room to begin a reply.
    static func hasReplyRoom(below bottom: CGFloat, in viewport: CGFloat) -> Bool {
        viewport - bottom >= replyRoom(in: viewport)
    }

    /// The part of the prompt above the held lines still scrolls with the history.
    private(set) var promptOffset: CGFloat = 0

    /// The tracker adopts a new prompt after its first layout.
    func promptOffset(for id: String?) -> CGFloat {
        id == anchorID ? promptOffset : 0
    }

    func notePromptOffset(_ offset: CGFloat) {
        promptOffset = holdsInPlace ? 0 : offset
    }

    /// The height the timeline shows its content in with the keyboard
    /// hidden: the tallest it has been at this width, since the keyboard only
    /// ever takes from it.
    private(set) var restingViewportHeight: CGFloat = 0
    /// The latest turn's own height before the space below it.
    private(set) var turnHeight: CGFloat = 0
    @ObservationIgnored private var viewportWidth: CGFloat = 0
    @ObservationIgnored private var viewportHeight: CGFloat = 0

    /// How much of the resting viewport the keyboard covers.
    var coveredHeight: CGFloat { max(0, restingViewportHeight - viewportHeight) }

    /// The latest turn's height when its prompt is at the top of the resting
    /// viewport and the timeline is scrolled to the end.
    var turnMinimumHeight: CGFloat {
        max(0, restingViewportHeight - Self.bottomTargetHeight)
    }

    /// Whether the latest turn still fits below its prompt held at the top,
    /// rather than having grown past the viewport.
    var isHolding: Bool {
        anchorID != nil && turnHeight <= turnMinimumHeight
    }

    /// Align the visible end of a padded turn when the keyboard covers part of it.
    var jumpAnchor: UnitPoint {
        let travel = turnMinimumHeight - viewportHeight
        guard travel > 0 else { return .top }
        return UnitPoint(x: 0.5, y: max(0, min(1, (turnHeight - viewportHeight) / travel)))
    }

    func setTurnHeight(_ height: CGFloat) {
        turnHeight = height
    }

    /// Records the size the timeline shows its content in. A new width, such
    /// as on rotation, starts afresh.
    func noteViewport(_ size: CGSize) {
        viewportHeight = size.height
        #if os(macOS)
        // No keyboard takes from a Mac's viewport: it's whatever the window and
        // composer leave, and the turn follows it.
        viewportWidth = size.width
        setRestingHeight(size.height)
        #else
        if size.width != viewportWidth {
            viewportWidth = size.width
            setRestingHeight(size.height)
        } else if size.height > restingViewportHeight {
            setRestingHeight(size.height)
        }
        #endif
    }

    /// Takes the height with the keyboard gone as the resting height, which
    /// may be shorter than before if the bars have grown.
    func keyboardDidHide() {
        setRestingHeight(viewportHeight)
    }

    /// A pending prompt still starts a separate turn on reopen. Keep its
    /// measurements if the same row is already on screen.
    func reset(pendingPromptID: String? = nil) {
        if let pendingPromptID, pendingPromptID == anchorID { return }
        anchorID = pendingPromptID
        turnHeight = 0
        if !followUps.isEmpty { followUps = [] }
    }

    private func setRestingHeight(_ height: CGFloat) {
        if restingViewportHeight != height { restingViewportHeight = height }
    }
}

extension View {
    /// Measure only the row starting the latest turn, including its images and spacing.
    func promptAnchor(_ space: TimelineAnchorSpace?) -> some View {
        coordinateSpace(.named(TimelineAnchorSpace.Space.row))
            .environment(space)
    }
}
