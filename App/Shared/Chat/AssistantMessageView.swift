import SwiftUI

/// Live activity groups into chips between notes. Finished work folds into one steps capsule.
struct AssistantMessageView: View {
    let blocks: [TranscriptBlock]
    let isStreaming: Bool
    let outline: ReplyOutline
    /// Forks the chat through this reply; nil where it can't be forked.
    var fork: (() -> Void)?
    @State private var selectedSteps: StepsSelection?
    #if os(macOS)
    /// Written here, read only by the actions, so hovering doesn't redraw the reply.
    @State private var hover = ReplyHover()
    #endif

    private enum StepsSelection: Hashable, Identifiable {
        case overview
        case activity(String)

        var id: Self { self }
    }

    var body: some View {
        let reply = AssistantReply(blocks: blocks, outline: outline, isLive: isStreaming)
        VStack(alignment: .leading, spacing: 10) {
            if !reply.steps.isEmpty {
                AssistantStepsButton(steps: reply.steps) {
                    selectedSteps = .overview
                }
            }
            ForEach(reply.sections) { section in
                ReplyDivider(blocks: section.opening)
                ForEach(section.rows) { row in
                    if let page = row.page {
                        ChatPageView(page: page)
                    } else if let text = row.text {
                        MarkdownText(text: text)
                    } else {
                        AssistantStepsButton(steps: row.blocks, isActivity: true, toolStatus: status(for: row)) {
                            selectedSteps = .activity(row.id)
                        }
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
        // Present from the reply so folding a finished run doesn't dismiss its sheet.
        .sheet(item: $selectedSteps) { selection in
            if case .activity(let id) = selection, let run = AssistantReply.activity(id: id, in: blocks, outline: outline) {
                AssistantStepsSheet(steps: run.blocks, isActivity: true)
            } else {
                AssistantStepsSheet(steps: reply.steps)
            }
        }
        #if os(macOS)
        .contentShape(.rect)
        .onHover { [hover] in hover.isHovered = $0 }
        #endif
        #if os(iOS)
        .animation(.default, value: isStreaming)
        #endif
    }

    private func status(for row: AssistantReply.Row) -> AgentThreadStatus? {
        row.blocks.last?.id == blocks.last?.id ? outline.toolStatus : nil
    }
}
