import Foundation

/// Splits a reply into what the timeline shows and the notes behind its header.
/// Its progress notes, which `ConversationTurns` picks once their turn has
/// finished, sit in the steps; every other note stays in the timeline.
struct AssistantReply {
    /// What the reply shows up to the next wake or compaction, in transcript order.
    struct Section: Identifiable {
        /// Its place in the reply. Block IDs can change once a provider saves the turn.
        let id: Int
        /// What it follows: the events that woke the agent to it, or the
        /// compaction before it. Empty for a wake with nothing shown before it.
        fileprivate(set) var opening: [TranscriptBlock] = []
        /// Adjacent text stays selectable as one document.
        fileprivate(set) var content: [TranscriptBlock] = []

        /// Returns whether the block starts content of its own.
        fileprivate mutating func append(_ block: TranscriptBlock) -> Bool {
            if let text = block.text, case .text(let previous, let id, _)? = content.last {
                content[content.endIndex - 1] = .text(previous + "\n\n" + text, id: id)
                return false
            }
            content.append(block)
            return true
        }

        fileprivate var isEmpty: Bool { content.isEmpty }
    }

    /// Folded progress notes in transcript order.
    let steps: [TranscriptBlock]
    /// The folded notes right above each piece of content, by its block ID,
    /// which fold away in place as the reply finishes.
    let stepsAbove: [String: [TranscriptBlock]]
    /// The sections with something to show. The last may have nothing yet while
    /// the reply is live, or after a compaction.
    let sections: [Section]

    var texts: [String] { sections.flatMap { $0.content.compactMap(\.text) } }

    /// All the visible text, for Copy.
    var text: String? {
        let texts = self.texts
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    /// Preserve the live document's block IDs and grouping for a reader.
    /// Notes that were already folded before this turn stay out of the text.
    func displaySections(blocks: [TranscriptBlock], outline: ReplyOutline, keeping foldedIDs: Set<String>?) -> [Section] {
        guard let foldedIDs, !outline.progressIDs.isSubset(of: foldedIDs) else { return sections }
        var visible = outline
        visible.progressIDs.formIntersection(foldedIDs)
        return AssistantReply(blocks: blocks, outline: visible, isLive: false).sections
    }

    init(blocks: [TranscriptBlock], outline: ReplyOutline, isLive: Bool) {
        var steps: [TranscriptBlock] = []
        var stepsAbove: [String: [TranscriptBlock]] = [:]
        var passed: [TranscriptBlock] = []
        var sections = [Section(id: 0)]
        var openings = 0
        func open(after opening: some Sequence<TranscriptBlock>) {
            openings += 1
            if sections[sections.endIndex - 1].isEmpty { sections.removeLast() }
            sections.append(Section(id: openings, opening: Array(opening)))
        }
        for (index, block) in blocks.enumerated() {
            if outline.wakeIDs.contains(block.id) {
                // Only pull-request updates are user-facing. Other events may contain commands.
                let reports = blocks[index...].prefix { $0.reporter != nil }
                open(after: reports.filter { $0.reporter?.isPullRequestUpdate == true })
            }
            let section = sections.endIndex - 1
            if block.event == .compacted {
                // What woke the agent is the news when it compacts before it answers.
                let isAnsweringWake = sections[section].isEmpty && sections[section].opening.first?.reporter != nil
                if !isAnsweringWake { open(after: [block]) }
                continue
            }
            if block.text != nil && outline.progressIDs.contains(block.id) {
                steps.append(block)
                passed.append(block)
            } else if block.text != nil || block.page != nil {
                if sections[section].append(block), !passed.isEmpty { stepsAbove[block.id] = passed }
                passed = []
            }
        }
        self.steps = steps
        self.stepsAbove = stepsAbove
        if let last = sections.last, last.isEmpty, !isLive, last.opening.first?.event == nil { sections.removeLast() }
        if sections.first?.opening.first?.reporter != nil { sections[0].opening = [] }
        self.sections = sections
    }
}

/// Where a reply's blocks go, from `ConversationTurns.outline(of:)`.
nonisolated struct ReplyOutline: Equatable {
    enum Timing: Equatable {
        case working(since: Date?)
        case worked(seconds: Int)
    }

    var timing: Timing?
    /// The text blocks that sit in its steps.
    var progressIDs: Set<String> = []
    /// The first block of each turn the agent woke up to, continuing the reply.
    var wakeIDs: Set<String> = []
}
