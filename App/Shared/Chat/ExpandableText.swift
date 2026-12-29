// Adapted from LynkChat.

import SwiftUI

/// A long prompt shown by its opening characters. The Mac expands it in place;
/// iPhone and iPad open the whole message in a sheet, so the timeline never
/// grows by screens of text.
struct ExpandableText: View {
    let text: String
    let maxCharacters: Int
    /// Skills to tint where the text names them.
    let skillNames: Set<String>
    let skillTint: Color

    @Environment(TimelineAnchorSpace.self) private var anchor: TimelineAnchorSpace?
    @State private var isExpanded = false
    @State private var showingFullText = false
    private let needsExpansion: Bool

    init(text: String, maxCharacters: Int, skillNames: Set<String>, skillTint: Color) {
        self.text = text
        self.maxCharacters = maxCharacters
        self.skillNames = skillNames
        self.skillTint = skillTint
        self.needsExpansion = text.count > maxCharacters
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            let label = Text(SkillMentions.attributed(displayedText, names: skillNames, tint: skillTint))
                .lineSpacing(2)
            label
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
                            } action: { anchor.promptOffset = $0 }
                    }
                }
                .coordinateSpace(.named(TimelineAnchorSpace.Space.text))

            if needsExpansion {
                #if os(macOS)
                Button(isExpanded ? "Show Less" : "Show More") {
                    isExpanded.toggle()
                }
                .buttonBorderShape(.capsule)
                // Plain on the bubble's colour, rather than in its accent.
                .tint(.primary)
                #else
                Button("Show More") {
                    showingFullText = true
                }
                .buttonBorderShape(.capsule)
                .sheet(isPresented: $showingFullText) {
                    FullMessageSheet(text: text)
                }
                #endif
            }
        }
    }

    private var displayedText: String {
        guard needsExpansion && !isExpanded else {
            return text
        }
        return String(text.prefix(maxCharacters))
    }
}

extension EnvironmentValues {
    /// How many characters of a long prompt its bubble shows before Show More.
    @Entry var promptPreviewLength = 400
}
