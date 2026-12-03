import SwiftUI

/// The folded work behind a reply: how many tool calls it took. While the
/// agent works it only counts them; once there's folded text to read or an
/// agent reported back, it opens every step in order, updating while the
/// agent still works. One view for both, so its capsule grows into the
/// button as a finished reply folds its notes into it.
struct AssistantStepsButton: View {
    let steps: [TranscriptBlock]
    /// Whether it opens the steps, rather than only counting tool calls.
    let opens: Bool
    /// Changes as a finished reply's notes fold in, to swell the capsule as they land.
    var absorbs = 0
    @State private var showingSteps = false
    /// The symbols and chevron already shown, before the latest change.
    /// Anything new grows into its place; nil until the chip first shows.
    @State private var settled: Set<String>?

    var body: some View {
        let symbols = Array(self.symbols.prefix(4))
        let parts = Set(symbols + (opens ? [Self.chevron] : []))
        Button {
            if opens { showingSteps = true }
        } label: {
            // Laid out by hand rather than animating an HStack's frame, which
            // in the timeline pushed the symbols out of the capsule mid-growth.
            KeyframeAnimator(initialValue: 1.0, trigger: parts) { arrival in
                let arriving = settled.map { parts.subtracting($0) } ?? []
                ChipRow(arrival: arrival) {
                    ForEach(symbols, id: \.self) { symbol in
                        Image(systemName: symbol)
                            .imageScale(.small)
                            .arriving(arriving.contains(symbol), arrival)
                    }
                    Text(label)
                        .font(.caption.monospacedDigit())
                    if opens {
                        Image(systemName: Self.chevron)
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .arriving(arriving.contains(Self.chevron), arrival)
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(0)
                SpringKeyframe(1, duration: Self.growth, spring: .snappy)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.background.secondary, in: .capsule)
            .keyframeAnimator(initialValue: 1.0, trigger: absorbs) { capsule, scale in
                capsule.scaleEffect(scale, anchor: .leading)
            } keyframes: { _ in
                // Holds while the notes shrink into it, swells as they land
                // (when it takes them in), then settles.
                CubicKeyframe(1, duration: FoldingNotes.landing - 0.06)
                CubicKeyframe(1.1, duration: 0.12)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy(extraBounce: 0.15))
            }
        }
        .buttonStyle(.plain)
        // While it only counts, it reads as a label, not a button.
        .allowsHitTesting(opens)
        .accessibilityRemoveTraits(opens ? [] : .isButton)
        .sheet(isPresented: $showingSteps) {
            AssistantStepsSheet(steps: steps)
        }
        .onAppear { settled = parts }
        .task(id: parts) {
            guard settled != parts else { return }
            // What arrived stays put once it has grown in.
            try? await Task.sleep(for: .seconds(Self.growth + 0.15))
            if !Task.isCancelled { settled = parts }
        }
    }

    private static let chevron = "chevron.right"
    /// How long a new symbol or the chevron takes to grow in.
    private static let growth = 0.35

    /// Notes and reports folded before any tool call has run are counted instead.
    private var label: String {
        let toolCount = steps.reduce(0) { $0 + $1.toolCount }
        guard toolCount == 0 else { return TranscriptBlock.toolCalls(toolCount) }
        let noun = steps.allSatisfy { $0.text != nil } ? "note" : "step"
        return steps.count == 1 ? "1 \(noun)" : "\(steps.count) \(noun)s"
    }

    /// Each kind of step once, in the order it first happened.
    private var symbols: [String] {
        var seen = Set<String>()
        return steps.map(\.symbolName).filter { seen.insert($0).inserted }
    }
}

/// The chip's symbols, count and chevron in a row, where the parts still
/// arriving take `arrival` of their width (and of the spacing beside them),
/// so the rest of the row and the capsule around it move aside as they grow.
private struct ChipRow: Layout {
    var arrival: Double
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let shares = subviews.map(share)
        var width: CGFloat = 0
        for index in subviews.indices {
            width += sizes[index].width * shares[index]
            if index > 0 { width += spacing * min(shares[index - 1], shares[index]) }
        }
        return CGSize(width: width, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let share = share(subviews[index])
            if index > 0 { x += spacing * min(self.share(subviews[index - 1]), share) }
            // Centered on its share of the row, which its scale shrinks it to fit.
            subviews[index].place(
                at: CGPoint(x: x + size.width * share / 2, y: bounds.midY),
                anchor: .center, proposal: ProposedViewSize(size))
            x += size.width * share
        }
    }

    private func share(_ subview: LayoutSubview) -> CGFloat {
        subview[ArrivingKey.self] ? arrival : 1
    }
}

private struct ArrivingKey: LayoutValueKey {
    static let defaultValue = false
}

private extension View {
    /// Grows a part arriving in the chip from nothing.
    func arriving(_ isArriving: Bool, _ arrival: Double) -> some View {
        scaleEffect(isArriving ? max(arrival, 0.001) : 1)
            .opacity(isArriving ? arrival : 1)
            .layoutValue(key: ArrivingKey.self, value: isArriving)
    }
}
