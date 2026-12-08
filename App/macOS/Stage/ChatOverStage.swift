import SwiftUI

/// Lays the chat out as a card in the chat area's corner, where its button
/// was, while it shows over what's on the stage there; leaves it as it is
/// otherwise. The card grows out of the button and shrinks back into it.
/// It shows the whole chat, its top and leading edges dragging to resize
/// it, or only the composer at its bottom, over the stage. The whole chat
/// opens up from that composer, which stays where it is.
struct ChatOverStageCard: ViewModifier {
    static let margin: CGFloat = 16
    /// About a chat's composer at rest, with the space below it.
    private static let composerHeight: CGFloat = 52

    /// How far the button and card sit from the bottom: above a side chat's
    /// composer, whose send button they'd cover otherwise.
    static func bottomMargin(over tab: StageTab?) -> CGFloat {
        switch tab {
        case .sideChat?: margin + composerHeight
        default: margin
        }
    }
    /// How the card grows out of the button: a touch quicker than it shrinks
    /// back, so it's there to type in sooner.
    static let openAnimation = Animation.smooth(duration: 0.28)
    static let closeAnimation = Animation.smooth(duration: 0.35)
    private static let cornerRadius: CGFloat = 18
    /// How far past the composer on its own the card lets its glass's
    /// shadow fall, which would otherwise end in a hard edge at the card's.
    private static let composerShadowRoom: CGFloat = 40
    /// Where the folded composer's circle sits inside the card's corner.
    private static let circle = ComposerBarLayout.collapsedCircleInsets
    /// The card's share of the chat area, kept between a size the chat
    /// reads well at and one that leaves the browser in view; never past
    /// the area's own edges.
    private static let widthFraction: CGFloat = 0.55
    private static let widthRange: ClosedRange<CGFloat> = 420...760
    private static let heightFraction: CGFloat = 0.75
    private static let heightRange: ClosedRange<CGFloat> = 520...900
    private static let promptPreviewLength = 180
    /// The smallest a drag leaves the card: its composer and a reply or two.
    private static let minimumSize = CGSize(width: 340, height: 300)
    /// How far the drag handles reach either side of the card's edges.
    private static let handleThickness: CGFloat = 8

    /// The chat area the card sits in.
    @State private var area: CGSize = .zero
    /// The composer at the card's bottom, which the whole chat opens up from.
    @State private var composerHeight = CardComposerHeight()
    /// The card's size as a drag of its edges started, and the size it was
    /// dragged to before, which a drag down to the composer leaves as it was.
    @State private var resizeStart: (size: CGSize, saved: CGSize?)?
    /// How far below the smallest card a drag of the top edge leaves only the composer.
    private static let collapseDistance: CGFloat = 100

    let isCard: Bool
    /// Grown to full size; laid out as a card but shrunk into the button
    /// while it opens or closes.
    let isExpanded: Bool
    /// The whole chat rather than only its composer.
    let showsChat: Bool
    /// The corner's distance from the bottom, as the button's.
    let bottomMargin: CGFloat
    /// The size the card was dragged to for this chat; nil sizes it from
    /// the chat area.
    @Binding var customSize: CGSize?
    let close: () -> Void
    /// Leaves only the composer showing.
    let collapse: () -> Void
    /// Puts the chat back in the chat area, in place of the stage it shows over.
    let expand: () -> Void

    func body(content: Content) -> some View {
        let isShrunk = isCard && !isExpanded
        let showsCard = isCard && showsChat
        let size = cardSize
        let shape = CardShape(isCard: isCard, cornerRadius: Self.cornerRadius, topInset: topInset(cardHeight: size.height))
        let clip = CardShape(isCard: isCard, cornerRadius: Self.cornerRadius, topInset: shape.topInset,
                             outset: isCard && !showsChat ? Self.composerShadowRoom : 0)
        return content
            .environment(composerHeight)
            // A long prompt shows less of itself in the card, which it
            // would otherwise fill.
            .transformEnvironment(\.promptPreviewLength) { if isCard { $0 = Self.promptPreviewLength } }
            .environment(\.showsComposerOnly, isCard && !showsChat)
            // The composer on its own grows out of the button as one piece
            // of glass, and folds back into it.
            .environment(\.isComposerCollapsed, isShrunk && !showsChat)
            // No wider than the composer grows, which would otherwise sit
            // centered away from the button.
            .frame(maxWidth: isCard ? (showsChat ? size.width : min(size.width, SessionChatLayout.maximumWidth)) : .infinity,
                   maxHeight: isCard ? size.height : .infinity)
            .clipShape(clip)
            .background {
                if isCard {
                    shape
                        .fill(Color(nsColor: .windowBackgroundColor))
                        .stroke(.separator)
                        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
                        .opacity(showsChat ? 1 : 0)
                }
            }
            // Its corner stays put, so the edges away from it drag.
            .overlay {
                if showsCard && !isShrunk { resizeHandles }
            }
            // Over the timeline's top corners, with no room kept for them.
            .overlay(alignment: .top) {
                if showsCard {
                    HStack {
                        cornerButton("Show Chat in Place", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
                        Spacer()
                        cornerButton("Show Composer Only", systemImage: "chevron.down", action: collapse)
                    }
                    .padding(10)
                }
            }
            // Folded, the composer takes the button's place, with its symbol.
            .overlay(alignment: .bottomTrailing) {
                if isCard && !showsChat {
                    ChatOverStageButton.symbol
                        .frame(width: ChatOverStageButton.size, height: ChatOverStageButton.size)
                        .padding(Self.circle)
                        .opacity(isShrunk ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            // The whole chat shrinks to the button's size and place, inside
            // its corner by as much as the folded composer's circle. Scaling
            // only draws it smaller, so the timeline doesn't lay out again.
            .scaleEffect(x: isShrunk && showsChat ? ChatOverStageButton.size / size.width : 1,
                         y: isShrunk && showsChat ? ChatOverStageButton.size / size.height : 1,
                         anchor: .bottomTrailing)
            .offset(x: isShrunk && showsChat ? -Self.circle.trailing : 0,
                    y: isShrunk && showsChat ? -Self.circle.bottom : 0)
            .opacity(isShrunk && showsChat ? 0 : 1)
            .allowsHitTesting(!isShrunk)
            .padding(isCard ? insets : EdgeInsets())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .onGeometryChange(for: CGSize.self, of: \.size) { area = $0 }
            .onExitCommand(perform: isCard ? close : nil)
    }

    /// The card's distance from the area's edges. Its composer's own
    /// margins put the field and Send circle in line with the button they
    /// grow out of, alone or with the whole chat above them.
    private var insets: EdgeInsets {
        EdgeInsets(top: Self.margin, leading: Self.margin - Self.circle.trailing,
                   bottom: bottomMargin - Self.circle.bottom, trailing: Self.margin - Self.circle.trailing)
    }

    /// How far down the card's top edge sits: just above the composer and
    /// its grabber while that shows on its own, so the whole chat opens up
    /// from it and folds back down into it.
    private func topInset(cardHeight: CGFloat) -> CGFloat {
        guard isCard, !showsChat, composerHeight.height > 0 else { return 0 }
        return max(cardHeight - composerHeight.height - ChatCardGrabber.reach, 0)
    }

    /// The smallest size until the area is measured, so a card opened with
    /// the view never lays the chat out at no size first.
    /// A size dragged to stays inside the area as that shrinks.
    private var cardSize: CGSize {
        guard area != .zero else { return CGSize(width: Self.widthRange.lowerBound, height: Self.heightRange.lowerBound) }
        if let customSize { return fitted(customSize) }
        func side(_ length: CGFloat, _ fraction: CGFloat, _ range: ClosedRange<CGFloat>, inset: CGFloat) -> CGFloat {
            max(min(range.upperBound, length - inset, max(range.lowerBound, length * fraction)), 1)
        }
        return CGSize(width: side(area.width, Self.widthFraction, Self.widthRange, inset: insets.leading + insets.trailing),
                      height: side(area.height, Self.heightFraction, Self.heightRange, inset: insets.top + insets.bottom))
    }

    /// No smaller than the card reads at, and no bigger than the area.
    private func fitted(_ size: CGSize) -> CGSize {
        let largest = CGSize(width: max(area.width - insets.leading - insets.trailing, 1),
                             height: max(area.height - insets.top - insets.bottom, 1))
        return CGSize(width: min(max(size.width, Self.minimumSize.width), largest.width),
                      height: min(max(size.height, Self.minimumSize.height), largest.height))
    }

    /// The top edge, the leading edge and the corner between them, each
    /// straddling its edge. A double-click goes back to the card's own size.
    private var resizeHandles: some View {
        let thickness = Self.handleThickness
        return ZStack {
            resizeHandle(position: .top, width: false, height: true)
                .frame(height: thickness)
                .frame(maxHeight: .infinity, alignment: .top)
                .offset(y: -thickness / 2)
            resizeHandle(position: .leading, width: true, height: false)
                .frame(width: thickness)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: -thickness / 2)
            resizeHandle(position: .topLeading, width: true, height: true)
                .frame(width: 2 * thickness, height: 2 * thickness)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -thickness / 2, y: -thickness / 2)
        }
    }

    private func resizeHandle(position: FrameResizePosition, width: Bool, height: Bool) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: position))
            // In the window's space: the handle moves with the edge it drags.
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    guard isCard, showsChat else { return }
                    let start = resizeStart ?? (cardSize, customSize)
                    resizeStart = start
                    let proposed = CGSize(width: width ? start.size.width - drag.translation.width : start.size.width,
                                          height: height ? start.size.height - drag.translation.height : start.size.height)
                    if height, proposed.height < Self.minimumSize.height - Self.collapseDistance {
                        // The handles go with the whole chat, ending the drag unended.
                        resizeStart = nil
                        customSize = start.saved
                        collapse()
                        return
                    }
                    customSize = fitted(proposed)
                }
                .onEnded { _ in resizeStart = nil })
            .onTapGesture(count: 2) {
                withAnimation(Self.openAnimation) { customSize = nil }
            }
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

    /// The card's rounded rectangle, its top edge `topInset` down and its
    /// other edges `outset` out; no edge at all in the chat's place, where
    /// the timeline scrolls on under the toolbar.
    private struct CardShape: Shape {
        let isCard: Bool
        let cornerRadius: CGFloat
        var topInset: CGFloat
        var outset: CGFloat = 0

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(topInset, outset) }
            set { (topInset, outset) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            guard isCard else { return Path(rect.insetBy(dx: -100_000, dy: -100_000)) }
            var card = rect.divided(atDistance: topInset, from: .minYEdge).remainder
            card = CGRect(x: card.minX - outset, y: card.minY, width: card.width + outset * 2, height: card.height + outset)
            return Path(roundedRect: card, cornerRadius: cornerRadius, style: .continuous)
        }
    }
}

extension EnvironmentValues {
    /// The chat shows only its composer, in the card over the stage.
    @Entry var showsComposerOnly = false
}

/// How tall the chat's composer stands at the bottom of the card over the
/// stage, as the chat measures it.
@Observable
final class CardComposerHeight {
    var height: CGFloat = 0
}

/// The handle above the composer while it shows on its own: a click or a
/// drag up shows the whole chat.
struct ChatCardGrabber: View {
    static let height: CGFloat = 16
    /// How far above the composer's top edge it reaches, just clear of the field.
    static let reach = height + 2
    let showChat: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 44, height: 7)
            .glassEffect(.regular, in: .capsule)
            .frame(width: 88, height: Self.height)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .top, directions: .outward))
            .onTapGesture(perform: showChat)
            .gesture(DragGesture(minimumDistance: 4).onEnded { drag in
                if drag.translation.height < -20 { showChat() }
            })
            .help("Show Chat")
            .accessibilityElement()
            .accessibilityLabel("Show Chat")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, showChat)
    }
}

/// The stage's corner button that shows the chat over it. Its bubble
/// pulses while the agent works; otherwise it's marked as the chat's row
/// in the sidebar is, for input it waits on or a result not yet read. It
/// swells and fades as the card grows out of it; the composer on its own
/// takes its place, folded into the same circle, and grows out of that.
struct ChatOverStageButton: View {
    /// As tall as the composer's field at rest, which folds into its circle.
    static let size = ComposerBarLayout.restingRowHeight
    static let symbolFont = Font.system(size: 15, weight: .medium)
    static var symbol: some View {
        Image(systemName: "bubble.left.fill")
            .font(symbolFont)
    }

    let item: HostTask
    let isCardExpanded: Bool
    /// The composer on its own shows in the button's place.
    let isComposerShown: Bool
    let open: () -> Void

    var body: some View {
        let status = item.listedStatus
        let isWorking = !item.task.isSettled && status == .processing
        Button(action: open) {
            Self.symbol
                .symbolEffect(.pulse, isActive: isWorking)
                .stageCornerCircle()
        }
        .buttonStyle(.plain)
        .help("Show Chat")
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
        .accessibilityLabel("Show Chat")
        .scaleEffect(isCardExpanded && !isComposerShown ? 2.5 : 1, anchor: .bottomTrailing)
        .opacity(isCardExpanded || isComposerShown ? 0 : 1)
        .allowsHitTesting(!isCardExpanded && !isComposerShown)
    }
}

extension View {
    /// A glass circle as big as the chat's button in the stage's corner, as
    /// the list's button in the opposite corner is too.
    func stageCornerCircle() -> some View {
        frame(width: ChatOverStageButton.size, height: ChatOverStageButton.size)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
    }
}
