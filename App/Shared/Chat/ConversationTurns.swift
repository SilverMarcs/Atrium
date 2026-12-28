import Foundation

/// A conversation's messages grouped by turn. A steer, a prompt sent while the
/// agent works, joins the turn it was sent into rather than starting one. A
/// reply the agent woke up to on its own, such as when a background command
/// or a subagent finishes after its turn ended, starts one without a prompt,
/// and continues the reply before it as one message.
///
/// Messages stay in the order they happened. Live replies show their progress.
/// Codex folds only commentary from turns with a final answer. Other providers
/// show the latest answer a turn gave in a finished reply. Its steps hold
/// that turn's short progress notes and, images aside, all its other turns
/// said, such as the status updates of the wakes before it. An update on a
/// watched pull request is news rather than work the agent was waiting on, so
/// the answer before one stays too.
struct ConversationTurns {
    private let provider: AgentProvider
    let messages: [TranscriptMessage]
    /// The running turn's replies.
    let liveIDs: Set<String>
    /// The call the running turn's reply ended with, while nothing came after
    /// it: no note since, and no prompt on its way.
    let latestToolCall: TranscriptToolCall?
    /// A trailing tool run shows progress in the reply itself.
    let toolStatus: AgentThreadStatus?
    /// Each finished turn's replies. They're judged only once a reply of
    /// theirs shows, so an update of a long chat doesn't judge all its history.
    private let finishedTurns: [[TranscriptMessage]]
    /// The finished turns each reply shows, by reply ID.
    private let replyTurns: [String: [Int]]
    /// The first block of each turn the agent woke up to, by the reply it continues.
    private let replyWakes: [String: Set<String>]

    init(provider: AgentProvider, messages: [TranscriptMessage], pendingPrompts: [PendingPrompt], status: AgentThreadStatus) {
        self.provider = provider
        // A prompt on its way that isn't a steer starts a new turn, so the one
        // before it has finished, even once the agent starts on that prompt.
        let isRunning = (status == .processing || status == .waiting)
            && !pendingPrompts.contains { !$0.isSteer }
        let start = isRunning ? messages.lastIndex(where: \.startsTurn) ?? 0 : messages.endIndex
        var joined: [TranscriptMessage] = []
        var liveIDs = Set<String>()
        var turns: [[TranscriptMessage]] = []
        var replyTurns: [String: [Int]] = [:]
        var replyWakes: [String: Set<String>] = [:]
        for (index, message) in messages.enumerated() {
            if message.startsTurn || turns.isEmpty { turns.append([]) }
            // A reply the agent woke up to continues the reply before it,
            // which runs again while it does.
            if message.isWake, joined.last?.role == .assistant {
                joined[joined.count - 1].blocks += message.blocks
                if let first = message.blocks.first { replyWakes[joined[joined.count - 1].id, default: []].insert(first.id) }
            } else {
                joined.append(message)
            }
            guard message.role == .assistant else { continue }
            let replyID = joined[joined.count - 1].id
            if index >= start {
                liveIDs.insert(replyID)
            } else {
                turns[turns.count - 1].append(message)
                replyTurns[replyID, default: []].append(turns.count - 1)
            }
        }
        self.messages = joined
        self.liveIDs = liveIDs
        finishedTurns = turns
        self.replyTurns = replyTurns
        self.replyWakes = replyWakes
        let running = messages[start...]
        let last = isRunning && pendingPrompts.isEmpty && running.last?.role == .assistant
            ? running.last?.blocks.last : nil
        latestToolCall = last?.latestToolCall
        toolStatus = (last?.toolCount ?? 0) > 0 ? status : nil
    }

    /// Antigravity and older hosts lack launch IDs. Only use a whole command
    /// that identifies a single step across the conversation in that case.
    func runningStepIDs(for sessions: [WireBackgroundSession]) -> Set<String> {
        var ids = Set(sessions.compactMap(\.stepID))
        let commands = Set(sessions.lazy.filter { $0.stepID == nil }.map(\.command))
        guard !commands.isEmpty else { return ids }
        var matches: [String: [String]] = [:]
        for message in messages {
            for block in message.blocks where block.toolCount == 1 {
                guard let call = block.latestToolCall, call.kind == .command,
                      let command = call.argument, commands.contains(command) else { continue }
                matches[command, default: []].append(block.id)
            }
        }
        for match in matches.values where match.count == 1 { ids.insert(match[0]) }
        return ids
    }

    /// What of `reply` sits in its steps, and where the agent woke up again.
    func outline(of reply: TranscriptMessage) -> ReplyOutline {
        ReplyOutline(toolStatus: messages.last?.id == reply.id ? toolStatus : nil,
                     progressIDs: progressIDs(in: reply), wakeIDs: replyWakes[reply.id] ?? [])
    }

    /// The text blocks of `reply` that sit in its steps.
    private func progressIDs(in reply: TranscriptMessage) -> Set<String> {
        let shown = Set(reply.blocks.map(\.id))
        let indices = replyTurns[reply.id] ?? []
        // Forks can inherit labeled Codex replies from another session.
        if provider == .codex || reply.blocks.contains(where: { $0.phase != nil }) {
            // A wake can add another answer without superseding the first.
            var commentary = Set<String>()
            for index in indices {
                let blocks = finishedTurns[index].flatMap(\.blocks)
                guard blocks.contains(where: { $0.phase == .finalAnswer }) else { continue }
                for block in blocks where block.phase == .commentary {
                    commentary.insert(block.id)
                }
            }
            return commentary.intersection(shown)
        }
        let turns = indices.map { TurnText(finishedTurns[$0].flatMap(\.blocks)) }
        // The latest answer stays, and so does the latest before each pull request update.
        var answered = Set<Int>()
        var isReplaced = false
        for (index, turn) in turns.enumerated().reversed() {
            if !isReplaced, !turn.answer.isDisjoint(with: shown) {
                answered.insert(index)
                isReplaced = true
            }
            if turn.isPullRequestUpdate { isReplaced = false }
        }
        let progress = turns.indices.reduce(into: Set<String>()) { progress, index in
            let turn = turns[index]
            // A turn answering in another reply, after a steer, is judged on
            // its own, as is every turn when the reply holds no answer.
            let answersElsewhere = !turn.answer.isEmpty && turn.answer.isDisjoint(with: shown)
            let folds = !answered.isEmpty && !answered.contains(index) && !answersElsewhere
            progress.formUnion(folds ? turn.foldable : turn.notes)
        }
        return progress.intersection(shown)
    }

    /// What one finished turn said, by block ID.
    private struct TurnText {
        /// The text after the turn's last tool call or report.
        /// Empty for a turn that ended without one, such as one
        /// stopped midway.
        var answer: Set<String> = []
        /// The progress notes written on the way to the answer. None without an
        /// answer, so a turn stopped midway keeps every note in view.
        var notes: Set<String> = []
        /// All its text but images, which stay in view.
        var foldable: Set<String> = []
        /// Whether an update on a watched pull request woke the agent to it.
        let isPullRequestUpdate: Bool

        init(_ blocks: [TranscriptBlock]) {
            isPullRequestUpdate = blocks.prefix { $0.reporter != nil }.contains { $0.reporter?.isPullRequestUpdate == true }
            foldable = Set(blocks.filter { $0.text.map(isMedia) == false }.map(\.id))
            // A note before the answer is progress unless it reads as
            // an answer of its own, as a report written before a final check does.
            let lastWork = blocks.lastIndex(where: { $0.text == nil && $0.page == nil && $0.event == nil })
            answer = Set(blocks[(lastWork ?? blocks.startIndex)...].filter { $0.text != nil }.map(\.id))
            if let lastWork, !answer.isEmpty {
                notes = Set(blocks[..<lastWork].filter { $0.text.map(isProgressNote) == true }.map(\.id))
            }
        }
    }

    /// A short note without structure or media. In 2,600 Claude turns, 97%
    /// of notes followed by a tool call were under 140 characters, while
    /// answers were mostly long, with lists, headings or tables.
    private static func isProgressNote(_ text: String) -> Bool {
        let limit = 400
        guard text.utf8.count <= limit * 4, text.count <= limit, !isMedia(text) else { return false }
        return !text.split(whereSeparator: \.isNewline).contains { line in
            let line = line.drop { $0 == " " || $0 == "\t" }
            let number = line.prefix { $0.isASCII && $0.isNumber }
            return ["#", "|", ">", "```", "~~~", "- ", "* ", "+ "].contains { line.hasPrefix($0) }
                || (!number.isEmpty && [". ", ") "].contains { line.dropFirst(number.count).hasPrefix($0) })
        }
    }

    private static func isMedia(_ text: String) -> Bool { text.contains("![") }
}
