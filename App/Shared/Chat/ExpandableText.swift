// Adapted from LynkChat.

import SwiftUI

/// A long prompt shown by its opening lines. The Mac expands it in place;
/// iPhone and iPad open the whole message in a sheet, so the timeline never
/// grows by screens of text.
struct ExpandableText: View {
    let text: String
    private let prompt: Text

    @Environment(TimelineAnchorSpace.self) private var anchor: TimelineAnchorSpace?
    @Environment(\.promptPreviewLines) private var previewLines
    @Environment(\.lineLimit) private var lineLimit
    #if os(macOS)
    @Environment(\.promptExpansion) private var expansion
    private var isExpanded: Bool { expansion.wrappedValue }
    #else
    private let isExpanded = false
    @State private var showingFullText = false
    #endif

    init(text: String, skillNames: Set<String>, skillTint: Color) {
        self.text = text
        self.prompt = Text(SkillMentions.attributed(text, names: skillNames, tint: skillTint))
    }

    var body: some View {
        let label = prompt.lineSpacing(2)
        let shown = label
            .lineLimit(isExpanded ? nil : min(previewLines, lineLimit ?? previewLines))
            .textSelection(.enabled)
            .background(alignment: .bottom) {
                if let anchor, !isExpanded {
                    // Measure the last lines without shortening or splitting the scrollable text.
                    label.lineLimit(TimelineAnchorSpace.heldLines)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            guard proxy.frame(in: .named(TimelineAnchorSpace.Space.text)).minY > 0.5 else { return 0 }
                            // Include the scroll margin so the preceding line clears the toolbar.
                            return proxy.frame(in: .named(TimelineAnchorSpace.Space.row)).minY + TimelineAnchorSpace.topMargin
                        } action: { anchor.notePromptOffset($0) }
                }
            }
            .coordinateSpace(.named(TimelineAnchorSpace.Space.text))
        // Decided as the bubble lays out, rather than a frame after it shows,
        // so a new bubble and its Show More appear together. Text that needs
        // the button keeps the same views expanded and collapsed.
        PreviewHeight {
            label.lineLimit(previewLines).hidden()
            ViewThatFits(in: .vertical) {
                // Fits only if one extra line does: that catches both wrapped
                // text and explicit line breaks.
                ZStack(alignment: .topTrailing) {
                    label.lineLimit(previewLines + 1).hidden()
                    shown
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .trailing, spacing: Self.buttonSpacing) {
                    shown
                    button
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if os(iOS)
        // Show More can disappear when the window widens while the sheet is open.
        .sheet(isPresented: $showingFullText) {
            FullMessageSheet(text: text)
        }
        #endif
    }

    private static let buttonSpacing: CGFloat = 3

    @ViewBuilder private var button: some View {
        #if os(macOS)
        Button(isExpanded ? "Show Less" : "Show More") {
            expansion.wrappedValue.toggle()
        }
        .buttonBorderShape(.capsule)
        // Plain on the bubble's colour, rather than in its accent.
        .tint(.primary)
        #else
        Button("Show More") {
            showingFullText = true
        }
        .buttonBorderShape(.capsule)
        #endif
    }
}

/// Offers its content the height of its first view, the text at its preview
/// lines, so a `ViewThatFits` can tell whether the whole text fits in them.
private struct PreviewHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[1].sizeThatFits(contentProposal(proposal.width, subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        subviews[1].place(at: bounds.origin, proposal: contentProposal(bounds.width, subviews))
    }

    private func contentProposal(_ width: CGFloat?, _ subviews: Subviews) -> ProposedViewSize {
        let limit = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        return ProposedViewSize(width: width, height: limit + 0.5)
    }
}

extension EnvironmentValues {
    #if os(macOS)
    @Entry var promptExpansion: Binding<Bool> = .constant(false)
    #endif
    /// How many lines of a long prompt its bubble shows before Show More.
    @Entry var promptPreviewLines = 6
}
