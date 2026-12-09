import Foundation

/// A conversation's messages grouped by turn. A steer, a prompt sent while the
/// agent works, joins the turn it was sent into rather than starting one. A
/// reply the agent woke up to on its own, such as when a background command
/// or a subagent finishes after its turn ended, starts one without a prompt,
/// and continues the reply before it as one message.
///
/// Messages stay in the order they happened. Live replies show their progress;
/// a finished turn keeps its progress notes in its replies' steps, judged turn
/// by turn, so a wake continuing a reply leaves the turn before it folded.
struct ConversationTurns {
    let messages: [TranscriptMessage]
    /// The running turn's replies.
    let liveIDs: Set<String>
    /// The call the running turn's reply ended with, while nothing came after
    /// it: no note since, and no prompt on its way.
    let latestToolCall: TranscriptToolCall?
    /// Each finished turn's replies. They're judged only once a reply of
    /// theirs shows, so an update of a long chat doesn't judge all its history.
    private let finishedTurns: [[TranscriptMessage]]
    /// The finished turns each reply shows, by reply ID.
    private let replyTurns: [String: [Int]]

    init(messages: [TranscriptMessage], pendingPrompts: [PendingPrompt], status: AgentThreadStatus) {
        // A prompt on its way that isn't a steer starts a new turn, so the one
        // before it has finished, even once the agent starts on that prompt.
        let isRunning = (status == .processing || status == .waiting)
            && !pendingPrompts.contains { !$0.isSteer }
        let start = isRunning ? messages.lastIndex(where: \.startsTurn) ?? 0 : messages.endIndex
        var joined: [TranscriptMessage] = []
        var liveIDs = Set<String>()
        var turns: [[TranscriptMessage]] = []
        var replyTurns: [String: [Int]] = [:]
        for (index, message) in messages.enumerated() {
            if message.startsTurn || turns.isEmpty { turns.append([]) }
            // A reply the agent woke up to continues the reply before it,
            // which runs again while it does.
            if message.isWake, joined.last?.role == .assistant {
                joined[joined.count - 1].blocks += message.blocks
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
        let running = messages[start...]
        latestToolCall = isRunning && pendingPrompts.isEmpty && running.last?.role == .assistant
            ? running.last?.blocks.last?.latestToolCall : nil
    }

    /// The text blocks of `reply` that sit in its steps: the progress notes
    /// of the finished turns it shows.
    func progressIDs(in reply: TranscriptMessage) -> Set<String> {
        guard let turns = replyTurns[reply.id] else { return [] }
        let progress = turns.reduce(into: Set<String>()) { $0.formUnion(Self.progress(ofTurn: finishedTurns[$1])) }
        return progress.isEmpty ? [] : progress.intersection(reply.blocks.map(\.id))
    }

    /// The progress notes of one finished turn, given its replies: what the
    /// agent said on its way to the answer. A turn that ended without an
    /// answer, such as one stopped midway, keeps every note in view.
    private static func progress(ofTurn replies: [TranscriptMessage]) -> Set<String> {
        let blocks = replies.flatMap(\.blocks)
        // Codex labels its own notes.
        if blocks.contains(where: { $0.phase != nil }) {
            guard blocks.contains(where: { $0.phase == .finalAnswer }) else { return [] }
            return Set(blocks.filter { $0.phase == .commentary }.map(\.id))
        }
        // Otherwise the answer is the text after the turn's last tool call or
        // report, and a note before one is progress unless it reads as an
        // answer of its own, as a report written before a final check does.
        guard let lastWork = blocks.lastIndex(where: { $0.text == nil && $0.page == nil }),
              blocks[lastWork...].contains(where: { $0.text != nil }) else { return [] }
        return Set(blocks[..<lastWork].filter { $0.text.map(isProgressNote) == true }.map(\.id))
    }

    /// A short note without structure or media. In 2,600 Claude turns, 97%
    /// of notes followed by a tool call were under 140 characters, while
    /// answers were mostly long, with lists, headings or tables.
    private static func isProgressNote(_ text: String) -> Bool {
        guard text.utf8.count <= 1200, text.count <= 300, !text.contains("![") else { return false }
        return !text.split(whereSeparator: \.isNewline).contains { line in
            let line = line.drop { $0 == " " || $0 == "\t" }
            let number = line.prefix { $0.isASCII && $0.isNumber }
            return ["#", "|", ">", "```", "~~~", "- ", "* ", "+ "].contains { line.hasPrefix($0) }
                || (!number.isEmpty && [". ", ") "].contains { line.dropFirst(number.count).hasPrefix($0) })
        }
    }
}
