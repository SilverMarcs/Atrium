import SwiftUI

/// Live activity groups into chips between notes. Finished work folds into one steps capsule.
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
                ReplyDivider(blocks: section.opening)
                ForEach(section.rows) { row in
                    if let page = row.page {
                        ChatPageView(page: page)
                    } else if let text = row.text {
                        MarkdownText(text: text)
                    } else {
                        AssistantStepsButton(steps: row.blocks, isActivity: true)
                    }
                }
                if let stop = section.stop {
                    ReplyDivider(blocks: [stop])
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
