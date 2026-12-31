import CoreGraphics

/// Keep only the boundaries that matter so a scroll doesn't update every
/// row on every frame. Coordinates are relative to the scroll view.
nonisolated struct HistoryRowPlacement: Equatable {
    let height: CGFloat
    let isNearby: Bool
    private let isAbove: Bool

    init(top: CGFloat, height: CGFloat, viewportHeight: CGFloat) {
        self.height = height
        isAbove = top + height <= 0
        // Prepare one screen ahead in either direction.
        isNearby = top + height > -viewportHeight && top < 2 * viewportHeight
    }

    /// A row that was above the reader can grow into the viewport. Use its
    /// old position to decide whether the change moved the text on screen.
    func adjustment(from old: Self, isReading: Bool) -> CGFloat {
        guard old.isAbove, isReading else { return 0 }
        return height - old.height
    }
}
