import SwiftUI

/// Lays the chat out as a card in the browser's corner, where its button
/// was, while it shows over the browser in the chat area; leaves it as it
/// is otherwise.
struct ChatOverBrowserCard: ViewModifier {
    static let margin: CGFloat = 16
    private static let size = CGSize(width: 420, height: 620)
    private static let cornerRadius: CGFloat = 18

    let isCard: Bool
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: isCard ? Self.size.width : .infinity, maxHeight: isCard ? Self.size.height : .infinity)
            .clipShape(CardShape(isCard: isCard, cornerRadius: Self.cornerRadius))
            .background {
                if isCard {
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .stroke(.separator)
                        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                }
            }
            // Over the timeline's leading top corner, which the agent's
            // replies reach only while the reader scrolls through them.
            .overlay(alignment: .topLeading) {
                if isCard {
                    Button("Hide Chat", systemImage: "chevron.down", action: close)
                        .labelStyle(.iconOnly)
                        .help("Hide Chat")
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.large)
                        .padding(10)
                }
            }
            .padding(isCard ? Self.margin : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .onExitCommand(perform: isCard ? close : nil)
    }

    /// The card's rounded rectangle; no edge at all in the chat's place, where
    /// the timeline scrolls on under the toolbar.
    private struct CardShape: Shape {
        let isCard: Bool
        let cornerRadius: CGFloat

        func path(in rect: CGRect) -> Path {
            isCard
                ? Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
                : Path(rect.insetBy(dx: -100_000, dy: -100_000))
        }
    }
}

/// The browser's corner button that shows the chat over it, with the
/// chat's status indicator.
struct ChatOverBrowserButton: View {
    let item: HostTask
    let open: () -> Void

    var body: some View {
        Button("Show Chat", systemImage: "bubble.left.fill", action: open)
            .labelStyle(.iconOnly)
            .help("Show Chat")
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
            .overlay(alignment: .topTrailing) {
                TaskStatusIndicator(
                    status: item.progressStatus,
                    hasUnreadResult: false,
                    isSettled: item.task.isSettled,
                    waitingOn: item.pendingRequests.first
                )
                .controlSize(.mini)
                .offset(x: 4, y: -4)
                .allowsHitTesting(false)
            }
    }
}
