import SwiftUI

/// A timeline shortcut, above the composer without taking space from the chat.
struct JumpToLatest: ViewModifier {
    let enabled: Bool
    var turn: TimelineAnchorSpace? = nil
    let jump: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Beyond the largest possible filler, further scrolling cannot change visibility.
    @State private var distance: CGFloat = 0

    func body(content: Content) -> some View {
        let filler = turn.map { max(0, $0.turnMinimumHeight - $0.turnHeight) } ?? 0
        let threshold: CGFloat = 80
        let visible = enabled && distance > filler + threshold
        let limit = (turn?.turnMinimumHeight ?? 0) + threshold
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                guard !geometry.contentFits else { return 0 }
                return geometry.distanceToEnd > limit ? .infinity : max(0, geometry.distanceToEnd)
            } action: { _, value in
                distance = value
            }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if visible {
                        Button("Jump to Latest", systemImage: "arrow.down", action: jump)
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                            .accessibilityHint("Shows the latest messages.")
                            .help("Jump to Latest")
                            .padding()
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.25, bounce: 0.1), value: visible)
            }
    }
}
