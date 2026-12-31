import SwiftUI

/// Whether the timeline stays at its newest message as content grows below
/// it: a reply streaming, the working indicator appearing, or a prompt being
/// sent. Only the reader scrolling away unpins it.
///
/// It's a plain class rather than view state, so scrolling never re-renders
/// the timeline's rows.
final class TimelinePin {
    private(set) var isPinned = true
    /// The requested alignment of the latest turn, until the reader scrolls
    /// or a jump targets the end instead. A reply can outgrow the viewport
    /// while the reader is still at its prompt.
    private(set) var turnAnchor: UnitPoint?
    /// The reader's finger is down, or the scroll they started is still
    /// coasting. Content growing meanwhile mustn't scroll under them.
    private(set) var isReaderScrolling = false
    /// A gesture takes over before the timeline decides its pin at rest.
    var isReading: Bool { isReaderScrolling || !isPinned }

    /// The end is within a screen of what the reader sees, close enough that
    /// opening the composer takes the timeline there.
    var isNearEnd = true
    /// The content fits in the view, which then rests at its top.
    var contentFits = false

    /// Remember where a resize should land, even once a reply fills the window.
    func follow(turnAt anchor: UnitPoint? = nil) {
        isPinned = true
        turnAnchor = anchor
    }

    func release() {
        isPinned = false
        turnAnchor = nil
    }

    /// A touch pauses automatic scrolling. Only actual movement releases
    /// the held prompt, and only a reader finishing a gesture changes the pin.
    func notePhase(_ phase: ScrollPhase, atBottom: Bool) {
        switch phase {
        case .tracking:
            isReaderScrolling = true
        case .interacting, .decelerating:
            isReaderScrolling = true
            turnAnchor = nil
        case .idle where isReaderScrolling:
            isReaderScrolling = false
            // A touch without a drag leaves a held prompt above the end.
            isPinned = turnAnchor != nil || atBottom
        default:
            break
        }
    }
}
