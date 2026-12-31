import SwiftUI

/// Keeps room below the latest turn on the Mac, so its prompt can be held at
/// the top of the timeline while the reply fills in under it, as on iPhone.
///
/// The turn's rows stay in the timeline's stack, rather than moving
/// into a container of their own each time a prompt starts a turn, which
/// would rebuild every row of the previous turn mid-send. Instead a filler
/// after the turn makes up whatever the turn lacks of the viewport's height.
/// Until the turn is measured, the filler is a whole viewport tall: there's
/// room to hold the prompt at once, and measuring only takes from the end.
@MainActor
@Observable
final class TurnFill {
  nonisolated static let coordinateSpace = "timeline"

  /// The top of the row holding the latest turn's prompt, in the timeline's space.
  private(set) var turnTop: CGFloat?
  /// Where the turn's rows, indicator and error end, in the timeline's space.
  private(set) var turnEnd: CGFloat?

  /// How tall the filler is, given how tall the turn must be.
  func height(minimum: CGFloat) -> CGFloat {
    max(0, minimum - (turnHeight ?? 0))
  }

  var turnHeight: CGFloat? {
    // Layout can report a new top before updating the end.
    // Treat an inverted pair as unmeasured so the gap never exceeds a screen.
    guard let turnTop, let turnEnd, turnEnd >= turnTop else { return nil }
    return turnEnd - turnTop
  }

  func noteTurnTop(_ top: CGFloat) {
    if turnTop != top { turnTop = top }
  }

  func noteTurnEnd(_ end: CGFloat) {
    if turnEnd != end { turnEnd = end }
  }

  /// A new prompt starts a turn the filler hasn't measured.
  func reset() {
    turnTop = nil
  }
}

/// Reports the top of the row that starts the latest turn.
struct TurnTopReporter: View {
  let fill: TurnFill
  let promptOffset: CGFloat

  var body: some View {
    // Padding on the target itself would also scroll the hidden lines into
    // view. Give the visible lines their own target after the hidden part.
    VStack(spacing: 0) {
      Color.clear.frame(height: promptOffset)
      Color.clear
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TurnFill.coordinateSpace)).minY } action: { top in
          fill.noteTurnTop(top)
        }
        .id(TimelineAnchorSpace.turnID)
    }
  }
}

/// The blank space after the latest turn, which its reply grows into.
struct TurnFiller: View {
  let fill: TurnFill
  let anchorSpace: TimelineAnchorSpace
  let isHolding: Bool
  /// Space the timeline keeps below its content, which counts towards the turn.
  let bottomGap: CGFloat

  var body: some View {
    // The whole viewport tall with the bottom gap, the timeline's end target.
    // The iPhone's minimum leaves out the point its own end target takes,
    // which here held the prompt a point short of where its copy flew.
    Color.clear
      .frame(height: isHolding ? fill.height(minimum: anchorSpace.restingViewportHeight - bottomGap) : 0)
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TurnFill.coordinateSpace)).minY } action: { end in
        fill.noteTurnEnd(end)
        if let height = fill.turnHeight { anchorSpace.setTurnHeight(height + bottomGap) }
      }
      .accessibilityHidden(true)
  }
}
