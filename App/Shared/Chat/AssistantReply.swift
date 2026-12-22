import Foundation

/// Splits a reply into what the timeline shows and the steps behind its chip.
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

        fileprivate mutating func append(_ block: TranscriptBlock) {
            if let text = block.text, case .text(let previous, let id, _)? = content.last {
                content[content.endIndex - 1] = .text(previous + "\n\n" + text, id: id)
            } else {
                content.append(block)
            }
        }

        var rows: [Row] { AssistantReply.rows(in: content) }

        /// Where the agent was stopped.
        fileprivate(set) var stop: TranscriptBlock?

        fileprivate var isEmpty: Bool { content.isEmpty && stop == nil }
    }

    /// Text and pages stand alone. Each uninterrupted stretch of activity
    /// has one button that keeps its identity as more steps arrive.
    struct Row: Identifiable {
        var blocks: [TranscriptBlock]
        var id: String { blocks[0].id }
        var text: String? { blocks[0].text }
        var page: TranscriptPage? { blocks[0].page }
        var isActivity: Bool { text == nil && page == nil }
    }

    static func rows(in blocks: [TranscriptBlock]) -> [Row] {
        var rows: [Row] = []
        for block in blocks {
            if block.text == nil, block.page == nil, rows.last?.isActivity == true {
                rows[rows.endIndex - 1].blocks.append(block)
            } else {
                rows.append(Row(blocks: [block]))
            }
        }
        return rows
    }

    /// Completed tool calls, reports and progress notes, in order.
    let steps: [TranscriptBlock]
    /// The sections with something to show. The last may have nothing yet while
    /// the reply is live, or after a compaction.
    let sections: [Section]

    var texts: [String] { sections.flatMap { $0.content.compactMap(\.text) } }

    /// All the visible text, for Copy.
    var text: String? {
        let texts = self.texts
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    init(blocks: [TranscriptBlock], outline: ReplyOutline, isLive: Bool) {
        var steps: [TranscriptBlock] = []
        var sections = [Section(id: 0)]
        var openings = 0
        var agents = Set<String>()
        func open(after opening: some Sequence<TranscriptBlock>) {
            openings += 1
            if sections[sections.endIndex - 1].isEmpty { sections.removeLast() }
            sections.append(Section(id: openings, opening: Array(opening)))
        }
        // A wake continues an older reply. Only its newest turn is live.
        let liveStart = isLive ? (blocks.lastIndex { outline.wakeIDs.contains($0.id) } ?? 0) : blocks.endIndex
        for (index, block) in blocks.enumerated() {
            if outline.wakeIDs.contains(block.id) {
                agents.removeAll()
                // Subagent reports share the tool activity chip. Only events get a divider.
                let reports = blocks[index...].prefix { $0.reporter != nil }
                open(after: reports.filter { $0.reporter?.event != nil })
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
            if block.page != nil || (block.text != nil && !outline.progressIDs.contains(block.id)) {
                sections[section].append(block)
                continue
            }
            // The agent already has a row where it started. Folding its report
            // lets matching tool runs on either side stay together, even live.
            if let sender = block.reporter, sender.event == nil, !sender.asksQuestion,
               let id = sender.sessionID, agents.remove(id) != nil { continue }
            if let session = block.latestToolCall?.agentSessionID { agents.insert(session) }
            if index >= liveStart, block.text == nil {
                // A wake only gets a divider when there is an earlier visible section.
                if section > 0, sections[section].opening.contains(where: { $0.id == block.id }) { continue }
                if outline.endsInFooter, index == blocks.count - 1 {
                    // Only the newest call is still active. Older hosts can send
                    // several calls in one block without their individual labels.
                    if case .tools(let count, let latest, let id) = block, count > 1 {
                        let previous = latest.flatMap { call in
                            call.kind(forCount: count) == .other ? nil : TranscriptToolCall(name: call.name)
                        }
                        sections[section].append(.tools(count: count - 1, latest: previous, id: id))
                    }
                } else {
                    sections[section].append(block)
                }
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
    var endsInFooter = false
    /// The text blocks that sit in its steps.
    var progressIDs: Set<String> = []
    /// The first block of each turn the agent woke up to, continuing the reply.
    var wakeIDs: Set<String> = []
}
