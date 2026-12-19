import SwiftUI

/// Live calls appear between notes. Finished work folds into one steps capsule.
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
                ForEach(section.content) { block in
                    if let page = block.page {
                        ChatPageView(page: page)
                    } else if let text = block.text {
                        MarkdownText(text: text)
                    } else {
                        AssistantStepRow(step: block)
                            .lineLimit(1)
                    }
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
