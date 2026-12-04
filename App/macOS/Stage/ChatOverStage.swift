import SwiftUI

/// Lays the chat out as a card in the chat area's corner, where its button
/// was, while it shows over what's on the stage there; leaves it as it is
/// otherwise. The card grows out of the button and shrinks back into it.
struct ChatOverStageCard: ViewModifier {
    static let margin: CGFloat = 16
    /// About a chat's composer at rest, with the space below it.
    private static let composerHeight: CGFloat = 52

    /// How far the button and card sit from the bottom: above a chat tab's
    /// composer, whose send button they'd cover otherwise.
    static func bottomMargin(over tab: StageTab?) -> CGFloat {
        switch tab {
        case .chat(let chat)? where chat.hasComposer: margin + composerHeight
        // Clear of the simulator's controls along the bottom.
        case .simulator?: margin + SimulatorControls.height
        default: margin
        }
    }
    /// How the card grows out of the button: a touch quicker than it shrinks
    /// back, so it's there to type in sooner.
    static let openAnimation = Animation.smooth(duration: 0.28)
    static let closeAnimation = Animation.smooth(duration: 0.35)
    private static let cornerRadius: CGFloat = 18
    /// The card's share of the chat area, kept between a size the chat
    /// reads well at and one that leaves the browser in view; never past
    /// the area's own edges.
    private static let widthFraction: CGFloat = 0.55
    private static let widthRange: ClosedRange<CGFloat> = 420...760
    private static let heightFraction: CGFloat = 0.75
    private static let heightRange: ClosedRange<CGFloat> = 520...900
    private static let promptPreviewLength = 180

    /// The chat area the card sits in.
    @State private var area: CGSize = .zero

    let isCard: Bool
    /// Grown to full size; laid out as a card but shrunk into the button
    /// while it opens or closes.
    let isExpanded: Bool
    /// The corner's distance from the bottom, as the button's.
    let bottomMargin: CGFloat
    let close: () -> Void
    /// Puts the chat back in the chat area, in place of the stage it shows over.
    let expand: () -> Void

    func body(content: Content) -> some View {
        let isShrunk = isCard && !isExpanded
        let size = cardSize
        return content
            // A long prompt shows less of itself in the card, which it
            // would otherwise fill.
            .transformEnvironment(\.promptPreviewLength) { if isCard { $0 = Self.promptPreviewLength } }
            .frame(maxWidth: isCard ? size.width : .infinity, maxHeight: isCard ? size.height : .infinity)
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
            .scaleEffect(x: isShrunk ? ChatOverStageButton.size / size.width : 1,
                         y: isShrunk ? ChatOverStageButton.size / size.height : 1,
                         anchor: .bottomTrailing)
            .opacity(isShrunk ? 0 : 1)
            .allowsHitTesting(!isShrunk)
            .padding(isCard ? EdgeInsets(top: Self.margin, leading: Self.margin, bottom: bottomMargin, trailing: Self.margin) : EdgeInsets())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .onGeometryChange(for: CGSize.self, of: \.size) { area = $0 }
            .onExitCommand(perform: isCard ? close : nil)
    }

    /// The smallest size until the area is measured, so a card opened with
    /// the view never lays the chat out at no size first.
    private var cardSize: CGSize {
        guard area != .zero else { return CGSize(width: Self.widthRange.lowerBound, height: Self.heightRange.lowerBound) }
        func side(_ length: CGFloat, _ fraction: CGFloat, _ range: ClosedRange<CGFloat>, inset: CGFloat) -> CGFloat {
            max(min(range.upperBound, length - inset, max(range.lowerBound, length * fraction)), 1)
        }
        return CGSize(width: side(area.width, Self.widthFraction, Self.widthRange, inset: 2 * Self.margin),
                      height: side(area.height, Self.heightFraction, Self.heightRange, inset: Self.margin + bottomMargin))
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

/// The stage's corner button that shows the chat over it. Its bubble
/// pulses while the agent works; otherwise it's marked as the chat's row
/// in the sidebar is, for input it waits on or a result not yet read. It
/// swells and fades as the card grows out of it.
struct ChatOverStageButton: View {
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
