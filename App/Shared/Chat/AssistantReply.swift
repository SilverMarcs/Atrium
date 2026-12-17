import Foundation

/// Splits a reply into what the timeline shows and the steps behind its chip.
/// Its progress notes, which `ConversationTurns` picks once their turn has
/// finished, sit in the steps; every other note stays in the timeline.
struct AssistantReply {
    /// What the reply shows up to the next wake or compaction, its pages above its text.
    struct Section: Identifiable {
        /// Its place in the reply. Block IDs can change once a provider saves the turn.
        let id: Int
        /// What it follows: the reports that woke the agent to it, or the
        /// compaction before it. Empty for a wake with nothing shown before it.
        fileprivate(set) var opening: [TranscriptBlock] = []
        /// The pages the agent showed, in order.
        fileprivate(set) var pages: [TranscriptBlock] = []
        /// The visible text as one document.
        fileprivate(set) var text: String?

        /// Where the agent was stopped.
        fileprivate(set) var stop: TranscriptBlock?

        fileprivate var isEmpty: Bool { pages.isEmpty && text == nil && stop == nil }
    }

    /// Tool calls, reports and progress notes, in order.
    let steps: [TranscriptBlock]
    /// The sections with something to show. The last may have nothing yet while
    /// the reply is live, or after a compaction.
    let sections: [Section]

    /// All the visible text, for Copy.
    var text: String? {
        let texts = sections.compactMap(\.text)
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    init(blocks: [TranscriptBlock], outline: ReplyOutline, isLive: Bool) {
        var steps: [TranscriptBlock] = []
        var sections = [Section(id: 0)]
        var openings = 0
        func open(after opening: some Sequence<TranscriptBlock>) {
            openings += 1
            if sections[sections.endIndex - 1].isEmpty { sections.removeLast() }
            sections.append(Section(id: openings, opening: Array(opening)))
        }
        for (index, block) in blocks.enumerated() {
            if outline.wakeIDs.contains(block.id) {
                open(after: blocks[index...].prefix { $0.reporter != nil })
            }
            let section = sections.endIndex - 1
            switch block.event {
            case .stopped:
                sections[section].stop = block
                continue
            case .compacted:
                // What woke the agent is the news when it compacts before it answers.
                let isAnsweringWake = sections[section].isEmpty && sections[section].opening.first?.reporter != nil
                if !isAnsweringWake { open(after: [block]) }
                continue
            case nil:
                break
            }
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
        if let last = sections.last, last.isEmpty, !isLive, last.opening.first?.event == nil { sections.removeLast() }
        if sections.first?.opening.first?.reporter != nil { sections[0].opening = [] }
        self.sections = sections
    }
}

/// Where a reply's blocks go, from `ConversationTurns.outline(of:)`.
nonisolated struct ReplyOutline: Equatable {
    /// The text blocks that sit in its steps.
    var progressIDs: Set<String> = []
    /// The first block of each turn the agent woke up to, continuing the reply.
    var wakeIDs: Set<String> = []
}
