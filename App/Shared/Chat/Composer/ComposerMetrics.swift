import SwiftUI

/// The composer's sizes and spacing, shared by everything shaped like it:
/// a command's input bar and the share sheet's message field.
nonisolated enum ComposerMetrics {
    /// The system bottom bar's metrics, which the composer at rest matches.
    static let rowHeight: CGFloat = 48
    /// The field at rest, and the circles beside it. The Mac's inline bar
    /// keeps the sizes of its earlier desktop composer: a 34pt field
    /// between 30pt circles.
    #if os(macOS)
    static let restingRowHeight: CGFloat = 34
    static let restingButtonSize: CGFloat = 30
    #else
    static let restingRowHeight: CGFloat = rowHeight
    static let restingButtonSize: CGFloat = rowHeight
    #endif
    static let menuControlSize: CGFloat = 44
    #if os(macOS)
    /// The Mac's inline bar keeps its earlier desktop composer's spacing.
    static let restingMargin: CGFloat = 10
    static let restingSpacing: CGFloat = 8
    #else
    static let restingMargin: CGFloat = 28
    static let restingSpacing: CGFloat = 12
    #endif
    /// Expanded, the panel nearly reaches the edges, as a focused search
    /// field does. On iPhone and iPad its corners stay concentric with the
    /// row's buttons.
    #if os(macOS)
    static let expandedMargin: CGFloat = 12
    #else
    static let expandedMargin: CGFloat = 8
    #endif
    #if os(macOS)
    /// The Mac's panel keeps the tighter corners of a grown Messages field.
    static let cornerRadius: CGFloat = 18
    #else
    static let cornerRadius: CGFloat = rowHeight / 2
    #endif
    /// The inline model menu, inside the field before dictation.
    #if os(macOS)
    static let inlineMenuSize: CGFloat = 28
    #else
    static let inlineMenuSize: CGFloat = menuControlSize
    #endif
    #if os(iOS)
    /// At rest the bar sits a little into the home indicator's margin, as
    /// the system bottom bar does, as far from the bottom as from the sides.
    static let restingBottomPadding = restingMargin - homeIndicatorHeight
    static let homeIndicatorHeight: CGFloat = 34
    #endif
    /// Growing into the panel above the keyboard, and back.
    static func expansionAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.4, extraBounce: 0.05)
    }
    /// The bar's distance from either side, for lining things up with it.
    static func margin(isExpanded: Bool) -> CGFloat { isExpanded ? expandedMargin : restingMargin }
    /// Between the row's menus and the buttons beside them.
    static let menuSpacing: CGFloat = 4
    /// The text's distance from the field's sides.
    static let textInset: CGFloat = 20
    /// Where the folded circle sits from the bar's bottom corner on the
    /// side it folds to: in from that side, and up by the bottom padding
    /// the Mac's bar keeps below its field.
    static let collapsedCircleSideMargin = restingMargin
    static let collapsedCircleBottomMargin = expandedMargin
}
