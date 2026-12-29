import SwiftUI

/// Progress notes fold into the elapsed time above the answer.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    let outline: ReplyOutline
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    @State private var showsSteps = false
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    var body: some View {
        let reply = AssistantReply(blocks: blocks, outline: outline, isLive: isStreaming)
        VStack(alignment: .leading, spacing: 10) {
            ReplyProgressHeader(timing: outline.timing, noteCount: reply.steps.count) {
                showsSteps = true
            }
            ForEach(reply.sections) { section in
                ReplyDivider(blocks: section.opening)
                ForEach(section.content) { block in
                    if let page = block.page {
                        ChatPageView(page: page)
                    } else if let text = block.text {
                        MarkdownText(text: text)
                    }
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
        .sheet(isPresented: $showsSteps) {
            AssistantStepsSheet(steps: reply.steps)
        }
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        #if os(iOS)
        .animation(.default, value: isStreaming)
        #endif
    }
}
