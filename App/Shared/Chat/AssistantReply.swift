import Foundation

/// Splits a reply into the notes the timeline shows and the steps behind its
/// chip. Every note stays in the timeline, while the reply runs and once it
/// has finished. Pages the agent showed stay above the text, where the agent
/// was told they appear.
struct AssistantReply {
    /// Tool calls and reports, in order, with tool calls between notes counted together.
    let steps: [TranscriptBlock]
    /// The notes as one document.
    let text: String?
    /// Every page the agent showed, in order.
    let pages: [TranscriptBlock]

    init(blocks: [TranscriptBlock]) {
        var steps: [TranscriptBlock] = []
        for block in blocks where block.text == nil && block.page == nil {
            if case .tools(let count, let latest, _) = block, case .tools(let previous, _, let id)? = steps.last {
                steps[steps.endIndex - 1] = .tools(count: previous + count, latest: latest, id: id)
            } else {
                steps.append(block)
            }
        }
        self.steps = steps
        pages = blocks.filter { $0.page != nil }
        let texts = blocks.compactMap(\.text)
        text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}
