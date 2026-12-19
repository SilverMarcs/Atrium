import SwiftUI

/// Relay's timeline shortcut, above the composer without taking space from the chat.
struct JumpToLatest: ViewModifier {
    let enabled: Bool
    let jump: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var awayFromEnd = false

    func body(content: Content) -> some View {
        let visible = enabled && awayFromEnd
        content
            // Like Relay, observe the full geometry so lazy row measurements
            // on Mac can clear the button after the initial scroll settles.
            .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, geometry in
                let away = !geometry.contentFits && geometry.distanceToEnd > 80
                if away != awayFromEnd { awayFromEnd = away }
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
