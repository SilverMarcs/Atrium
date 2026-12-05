import Foundation

/// Shows all text while the agent works. Once it finishes with an answer,
/// progress moves behind the steps chip; partial and final answers stay visible.
/// Unclassified text and pages keep their existing presentation.
struct AssistantReply {
    /// Tool calls, reports and folded commentary, in order.
    let steps: [TranscriptBlock]
    /// The visible text as one document, also used by Copy.
    let text: String?
    /// Every page the agent showed, in order.
    let pages: [TranscriptBlock]

    init(blocks: [TranscriptBlock], isStreaming: Bool = false, hasTurnAnswer: Bool? = nil) {
        // An answer item can finish before the turn does. With no final
        // answer (for example, an interrupted turn), keep progress visible.
        let foldsCommentary = !isStreaming && (hasTurnAnswer ?? blocks.contains { $0.phase == .finalAnswer })
        var steps: [TranscriptBlock] = []
        var texts: [String] = []
        for block in blocks {
            if let text = block.text, !foldsCommentary || block.phase != .commentary {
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
