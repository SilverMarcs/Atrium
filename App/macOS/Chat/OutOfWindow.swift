import SwiftUI

extension View {
    /// Keeps the view laid out but out of sight, so it comes back as it was.
    /// Transparent text views still take clicks meant for the views above
    /// them, so it also moves out of the window: at once, or after `delay`
    /// to let a fade finish.
    func outOfWindow(_ isHidden: Bool, after delay: Duration = .zero) -> some View {
        modifier(OutOfWindow(isHidden: isHidden, delay: delay))
    }
}

private struct OutOfWindow: ViewModifier {
    let isHidden: Bool
    let delay: Duration
    /// Moved away once the delay has passed.
    @State private var isAway = false

    func body(content: Content) -> some View {
        let isMoved = isHidden && (delay == .zero || isAway)
        return content
            .offset(x: isMoved ? 100_000 : 0)
            // Moved at once, never slid in from far away, while the fade
            // outside it still animates. Anything else changing inside the
            // content in that same update doesn't animate either.
            .transaction(value: isMoved) { $0.animation = nil }
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
            .task(id: isHidden) {
                guard isHidden, delay > .zero else { return isAway = false }
                guard (try? await Task.sleep(for: delay)) != nil else { return }
                isAway = true
            }
    }
}
