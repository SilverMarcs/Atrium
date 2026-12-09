import SwiftUI

/// An agent's reply. One chip above its text counts every tool call it made,
/// and opens its reports and the progress notes of a finished turn. While
/// working, all text stays visible. Pages sit between the chip and text; Copy
/// and Fork below it.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    /// The notes that sit in its steps, from `ConversationTurns.progressIDs(in:)`.
    let progressIDs: Set<String>
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    var body: some View {
        let reply = AssistantReply(blocks: blocks, progressIDs: progressIDs)
        VStack(alignment: .leading, spacing: 10) {
            if !reply.steps.isEmpty {
                AssistantStepsButton(steps: reply.steps)
            }
            ForEach(reply.pages) { block in
                if let page = block.page {
                    ChatPageView(page: page)
                }
            }
            // The notes read as one document, so they select together.
            if let text = reply.text {
                MarkdownText(text: text)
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
