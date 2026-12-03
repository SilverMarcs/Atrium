import SwiftUI

/// The notes a reply showed while it ran, minimizing into its steps chip once
/// it finishes: they shrink towards the chip's leading symbols and slip
/// behind it, while the space they took closes, so the closing text below
/// rides up. The fold's timings live here, for the reply and chip to share.
struct FoldingNotes: View {
    static let duration = 0.5
    /// When the notes, nearly gone, reach the chip.
    static let landing = 0.36
    /// How long a closing text that arrived with the end takes to fade in.
    static let reveal = 0.4
    /// From landing until the fold is over: the notes, the chip's growth and
    /// the closing text have all settled.
    static let settling = reveal + 0.05
    /// Set on the animated views themselves: the Mac timeline's rows turn
    /// off the animations of transactions passing through them.
    static let animation = Animation.timingCurve(0.45, 0, 0.55, 1, duration: duration)
    /// The coordinate space the chip and the notes are measured in.
    static let space = "assistantReply"
    /// About the space between paragraphs, where the text below sat in the
    /// one document the reply showed as it ended.
    private static let gap: CGFloat = 16

    let text: String
    /// Where the notes shrink to, in `space`.
    let target: CGPoint
    @State private var progress = 0.0
    @State private var origin: CGPoint?

    var body: some View {
        MarkdownText(text: text)
            .padding(.bottom, Self.gap)
            .modifier(NotesMinimize(progress: progress, target: origin.map { CGPoint(x: target.x - $0.x, y: target.y - $0.y) }))
            .animation(Self.animation, value: progress)
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(Self.space)).origin } action: { point in
                if origin == nil { origin = point }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { progress = 1 }
    }
}

/// Shrinks the notes towards `target`, relative to their top leading corner,
/// as their frame closes from the bottom.
private struct NotesMinimize: ViewModifier, Animatable {
    var progress: Double
    let target: CGPoint?

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// How small the notes get as they reach the chip.
    private static let endScale = 0.04

    func body(content: Content) -> some View {
        ClosingLayout(progress: progress) {
            content
                .visualEffect { [progress, target, endScale = Self.endScale] content, proxy in
                    let size = proxy.size
                    let anchor = target.map {
                        UnitPoint(x: $0.x / max(size.width, 1), y: $0.y / max(size.height, 1))
                    } ?? .topLeading
                    let scale = 1 - (1 - endScale) * progress
                    return content
                        .scaleEffect(scale, anchor: anchor)
                        .opacity(1 - pow(progress, 3))
                }
        }
    }
}

/// Takes `1 - progress` of its content's height while laying the content
/// out whole from its top, so the shrinking content stays above whatever
/// follows: it shrinks faster than the frame closes.
private struct ClosingLayout: Layout {
    var progress: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(proposal) else { return .zero }
        return CGSize(width: size.width, height: size.height * (1 - progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subview.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}
