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
    @State private var needsExpansion = false

    init(text: String, skillNames: Set<String>, skillTint: Color) {
        self.text = text
        self.prompt = Text(SkillMentions.attributed(text, names: skillNames, tint: skillTint))
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            let label = prompt.lineSpacing(2)
            label
                .lineLimit(isExpanded ? nil : min(previewLines, lineLimit ?? previewLines))
                .textSelection(.enabled)
                .background {
                    if !isExpanded {
                        // One extra line catches both wrapped text and explicit line breaks.
                        // Keep the bubble's width but let the extra line grow past its height.
                        label.lineLimit(previewLines + 1)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onPreferenceChange(Text.LayoutKey.self) { layouts in
                                needsExpansion = (layouts.first?.layout.count ?? 0) > previewLines
                            }
                            .id(previewLines)
                    }
                }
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

            if isExpanded || needsExpansion {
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
        #if os(iOS)
        // Show More can disappear when the window widens while the sheet is open.
        .sheet(isPresented: $showingFullText) {
            FullMessageSheet(text: text)
        }
        #endif
    }
}

extension EnvironmentValues {
    #if os(macOS)
    @Entry var promptExpansion: Binding<Bool> = .constant(false)
    #endif
    /// How many lines of a long prompt its bubble shows before Show More.
    @Entry var promptPreviewLines = 6
}
