import Foundation

/// Splits a reply into what the timeline shows and the steps behind its chip.
/// Its progress notes, which `ConversationTurns` picks once their turn has
/// finished, sit in the steps; every other note stays in the timeline.
struct AssistantReply {
    /// What one turn of the reply shows, its pages above its text.
    struct Section: Identifiable {
        /// The turn's place in the reply. Block IDs can change once a provider saves the turn.
        let id: Int
        /// The reports that woke the agent to it. Empty for the first section, which follows nothing.
        fileprivate(set) var wake: [TranscriptBlock] = []
        /// The pages the agent showed, in order.
        fileprivate(set) var pages: [TranscriptBlock] = []
        /// The visible text as one document.
        fileprivate(set) var text: String?

        fileprivate var isEmpty: Bool { pages.isEmpty && text == nil }
    }

    /// Tool calls, reports and progress notes, in order.
    let steps: [TranscriptBlock]
    /// The turns with something to show, and while the reply is live, its
    /// latest, which may have nothing yet.
    let sections: [Section]

    /// All the visible text, for Copy.
    var text: String? {
        let texts = sections.compactMap(\.text)
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    init(blocks: [TranscriptBlock], outline: ReplyOutline, isLive: Bool) {
        var steps: [TranscriptBlock] = []
        var sections = [Section(id: 0)]
        for (index, block) in blocks.enumerated() {
            if outline.wakeIDs.contains(block.id) {
                sections.append(Section(id: sections.count, wake: Array(blocks[index...].prefix { $0.reporter != nil })))
            }
            let section = sections.endIndex - 1
            if let text = block.text, !outline.progressIDs.contains(block.id) {
                sections[section].text = sections[section].text.map { $0 + "\n\n" + text } ?? text
                continue
            }
            if block.page != nil {
                sections[section].pages.append(block)
                continue
            }
            if case .tools(let count, let latest, _) = block, case .tools(let previous, _, let id)? = steps.last {
                steps[steps.endIndex - 1] = .tools(count: previous + count, latest: latest, id: id)
            } else {
                steps.append(block)
            }
        }
        self.steps = steps
        let latest = sections.count - 1
        sections.removeAll { $0.isEmpty && !(isLive && $0.id == latest) }
        if !sections.isEmpty { sections[0].wake = [] }
        self.sections = sections
    }
}

/// Where a reply's blocks go, from `ConversationTurns.outline(of:)`.
struct ReplyOutline: Equatable {
    /// The text blocks that sit in its steps.
    var progressIDs: Set<String> = []
    /// The first block of each turn the agent woke up to, continuing the reply.
    var wakeIDs: Set<String> = []
}
