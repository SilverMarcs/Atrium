import Foundation

/// Splits a reply into the notes the timeline shows and the steps behind its
/// chip. Its progress notes, which `ConversationTurns` picks once its turn
/// has finished, sit in the steps; every other note stays in the timeline.
/// Pages stay above the text.
struct AssistantReply {
    /// Tool calls, reports and progress notes, in order.
    let steps: [TranscriptBlock]
    /// The visible text as one document, also used by Copy.
    let text: String?
    /// Every page the agent showed, in order.
    let pages: [TranscriptBlock]

    init(blocks: [TranscriptBlock], progressIDs: Set<String>) {
        var steps: [TranscriptBlock] = []
        var texts: [String] = []
        for block in blocks {
            if let text = block.text, !progressIDs.contains(block.id) {
                texts.append(text)
                continue
            }
            if block.page != nil { continue }
            if case .tools(let count, let latest, _) = block, case .tools(let previous, _, let id)? = steps.last {
                steps[steps.endIndex - 1] = .tools(count: previous + count, latest: latest, id: id)
            } else {
                steps.append(block)
            }
        }
        self.steps = steps
        pages = blocks.filter { $0.page != nil }
        text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}
