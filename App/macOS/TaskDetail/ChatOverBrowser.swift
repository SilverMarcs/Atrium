import SwiftUI

/// Lays the chat out as a card in the browser's corner, where its button
/// was, while it shows over the browser in the chat area; leaves it as it
/// is otherwise. The card grows out of the button and shrinks back into it.
struct ChatOverBrowserCard: ViewModifier {
    static let margin: CGFloat = 16
    /// How the card grows out of the button and shrinks back into it.
    static let animation = Animation.smooth(duration: 0.35)
    private static let size = CGSize(width: 504, height: 620)
    private static let cornerRadius: CGFloat = 18

    let isCard: Bool
    /// Grown to full size; laid out as a card but shrunk into the button
    /// while it opens or closes.
    let isExpanded: Bool
    let close: () -> Void
    /// Puts the chat back in the chat area, in place of what it shows over.
    let expand: () -> Void

    func body(content: Content) -> some View {
        let isShrunk = isCard && !isExpanded
        return content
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
            // Over the timeline's top corners, with no room kept for them.
            .overlay(alignment: .top) {
                if isCard {
                    HStack {
                        cornerButton("Show Chat in Place", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
                        Spacer()
                        cornerButton("Hide Chat", systemImage: "chevron.down", action: close)
                    }
                    .padding(10)
                }
            }
            // Shrunk to the button's size at the corner they share. Scaling
            // only draws it smaller, so the timeline doesn't lay out again.
            .scaleEffect(x: isShrunk ? ChatOverBrowserButton.size / Self.size.width : 1,
                         y: isShrunk ? ChatOverBrowserButton.size / Self.size.height : 1,
                         anchor: .bottomTrailing)
            .opacity(isShrunk ? 0 : 1)
            .allowsHitTesting(!isShrunk)
            .padding(isCard ? Self.margin : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .onExitCommand(perform: isCard ? close : nil)
    }

    /// A small symbol in the large glass button's 21pt circle.
    private func cornerButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 9, height: 9)
        }
        .help(title)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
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

/// The browser's corner button that shows the chat over it. Its bubble
/// pulses while the agent works; otherwise it's marked as the chat's row
/// in the sidebar is, for input it waits on or a result not yet read. It
/// swells and fades as the card grows out of it.
struct ChatOverBrowserButton: View {
    /// About the extra-large glass circle's size.
    static let size: CGFloat = 40

    let item: HostTask
    let isCardExpanded: Bool
    let open: () -> Void

    var body: some View {
        let status = item.listedStatus
        let isWorking = !item.task.isSettled && status == .processing
        Button("Show Chat", systemImage: "bubble.left.fill", action: open)
            .labelStyle(.iconOnly)
            .symbolEffect(.pulse, isActive: isWorking)
            .help("Show Chat")
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
            .overlay(alignment: .topTrailing) {
                if !isWorking {
                    TaskStatusIndicator(
                        status: status,
                        hasUnreadResult: item.task.hasUnreadResult,
                        isSettled: item.task.isSettled,
                        waitingOn: item.pendingRequests.first
                    )
                    .offset(x: 4, y: -4)
                    .allowsHitTesting(false)
                }
            }
            .scaleEffect(isCardExpanded ? 2.5 : 1, anchor: .bottomTrailing)
            .opacity(isCardExpanded ? 0 : 1)
            .allowsHitTesting(!isCardExpanded)
    }
}
