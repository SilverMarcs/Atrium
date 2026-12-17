import SwiftUI

/// An agent's reply. One chip above its text counts every tool call it made,
/// and opens its reports and the progress notes of a finished turn. While
/// working, all text stays visible. Each section's pages sit above its text, and
/// pills tell what happened between sections; Copy and Fork sit below.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    let outline: ReplyOutline
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    var body: some View {
        let reply = AssistantReply(blocks: blocks, outline: outline, isLive: isStreaming)
        VStack(alignment: .leading, spacing: 10) {
            if !reply.steps.isEmpty {
                AssistantStepsButton(steps: reply.steps)
            }
            ForEach(reply.sections) { section in
                ReplyPill(blocks: section.opening)
                ForEach(section.pages) { block in
                    if let page = block.page {
                        ChatPageView(page: page)
                    }
                }
                // A section's notes read as one document, so they select together.
                if let text = section.text {
                    MarkdownText(text: text)
                }
                if let stop = section.stop {
                    ReplyPill(blocks: [stop])
                }
            }
            if !isStreaming, reply.text != nil || fork != nil {
                #if os(macOS)
                ReplyActions(text: reply.text, fork: fork, hover: hover)
                #else
                ReplyActions(text: reply.text, fork: fork)
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        #if os(iOS)
        .animation(.default, value: isStreaming)
        #endif
    }
}
