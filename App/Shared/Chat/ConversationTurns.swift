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
    private let timings: [String: ReplyOutline.Timing]
    let messages: [TranscriptMessage]
    /// The running turn's replies.
    let liveIDs: Set<String>
    /// What the running turn is doing, and since when while no reply says.
    private let activity: Footer?
    /// Each finished turn's replies. They're judged only once a reply of
    /// theirs shows, so an update of a long chat doesn't judge all its history.
    private let finishedTurns: [[TranscriptMessage]]
    /// The finished turns each reply shows, by reply ID.
    private let replyTurns: [String: [Int]]
    /// The first block of each turn the agent woke up to, by the reply it continues.
    private let replyWakes: [String: Set<String>]

    init(provider: AgentProvider, messages: [TranscriptMessage], pendingPrompts: [PendingPrompt], status: AgentThreadStatus) {
        self.provider = provider
        // Status and transcript arrive independently. Never restart the previous
        // turn's clock while waiting for the next prompt.
        let isRunning = status.isWorking && messages.last?.turnEndedAt == nil
            && messages.last?.blocks.last?.event != .stopped
            && !pendingPrompts.inFlight.contains { !$0.isSteer }
        let start = isRunning ? messages.lastIndex(where: \.startsTurn) ?? 0 : messages.endIndex
        var joined: [TranscriptMessage] = []
        var liveIDs = Set<String>()
        var turns: [[TranscriptMessage]] = []
        var replyTurns: [String: [Int]] = [:]
        var replyWakes: [String: Set<String>] = [:]
        var timings: [String: ReplyOutline.Timing] = [:]
        var turnStart: Date?
        // Each turn's replies as shown, and its clock.
        var clocks: [(replyIDs: [String], timing: ReplyOutline.Timing?)] = []
        for (index, message) in messages.enumerated() {
            if message.startsTurn || turns.isEmpty {
                turns.append([])
                turnStart = message.turnStartedAt
                clocks.append(([], nil))
            }
            // A reply the agent woke up to continues the reply before it,
            // which runs again while it does.
            if message.isWake, joined.last?.role == .assistant {
                joined[joined.count - 1].appendReply(message)
                if let first = message.blocks.first { replyWakes[joined[joined.count - 1].id, default: []].insert(first.id) }
            } else {
                joined.append(message)
            }
            guard message.role == .assistant else { continue }
            let replyID = joined[joined.count - 1].id
            if clocks[clocks.count - 1].replyIDs.last != replyID { clocks[clocks.count - 1].replyIDs.append(replyID) }
            clocks[clocks.count - 1].timing = nil
            if index >= start {
                liveIDs.insert(replyID)
                if status == .processing { clocks[clocks.count - 1].timing = .working(since: turnStart) }
            } else {
                if let turnStart, let end = message.turnEndedAt, end >= turnStart,
                   let seconds = Int(exactly: end.timeIntervalSince(turnStart).rounded(.down)) {
                    clocks[clocks.count - 1].timing = .worked(seconds: seconds)
                }
                turns[turns.count - 1].append(message)
                replyTurns[replyID, default: []].append(turns.count - 1)
            }
        }
        func showsNothing(_ message: TranscriptMessage) -> Bool {
            message.role == .assistant && !message.blocks.contains {
                $0.text != nil || $0.page != nil || $0.event == .compacted
            }
        }
        // One clock per turn, above its first reply with something to show. A
        // steer can split the answer across several rows, and the clock stays
        // where it is so that nothing above the steer moves. Until there's
        // such a reply, it joins the activity instead.
        var clock: Date?
        let silentIDs = Set(joined.filter(showsNothing).map(\.id))
        for (replyIDs, timing) in clocks {
            for id in replyIDs { timings[id] = nil }
            let shownID = replyIDs.first { !silentIDs.contains($0) }
            if case .working(let since)? = timing {
                if let shownID { timings[shownID] = timing } else { clock = since }
            } else if let id = shownID ?? replyIDs.last {
                timings[id] = timing
            }
        }
        let isAwaited = isRunning && !liveIDs.isEmpty
            && (messages.last?.role == .user || !pendingPrompts.inFlight.isEmpty || joined.last.map(showsNothing) == true)
        // A stopped or tool-only reply with nothing to display must not leave
        // an empty row (and its padding) between prompts.
        joined.removeAll { timings[$0.id] == nil && silentIDs.contains($0.id) }
        self.timings = timings
        self.messages = joined
        self.liveIDs = liveIDs
        finishedTurns = turns
        self.replyTurns = replyTurns
        self.replyWakes = replyWakes
        activity = isRunning ? Self.activity(in: messages[start...], isAwaited: isAwaited).map { .activity($0, since: clock) } : nil
    }

    /// What the running turn is doing: the last kind of tool it used, until it
    /// uses another or writes its answer. Only Codex says which text that is:
    /// under the others' it stands until the turn ends. There's always more to come while it's
    /// awaited.
    private static func activity(in turn: ArraySlice<TranscriptMessage>, isAwaited: Bool) -> String? {
        let replies = turn.filter { $0.role == .assistant }
        let last = replies.last?.blocks.last
        guard isAwaited || (last != nil && last?.phase != .partialAnswer && last?.phase != .finalAnswer) else { return nil }
        switch replies.last(where: { $0.lastToolKind != nil })?.lastToolKind {
        case .read: return "Reading"
        case .edit: return "Editing"
        case .search: return "Searching"
        case .web: return "Searching the web"
        case .image: return "Viewing images"
        case .agent: return "Working with agents"
        case .command: return "Running commands"
        case .build: return "Building"
        case .test: return "Testing"
        case .install: return "Installing"
        case .git: return "Using Git"
        case .wait: return "Waiting"
        case .browse: return "Browsing"
        case .simulator: return "Using the simulator"
        case .computer: return "Using the computer"
        case .plan: return "Planning"
        case .tool: return "Using tools"
        // Text that may be the answer itself promises nothing after it.
        case nil: return isAwaited || last?.phase == .commentary || last?.text == nil ? "Thinking" : nil
        }
    }

    enum Footer: Equatable {
        /// Nothing has come back yet.
        case starting
        /// What the agent is doing, and since when while no reply above says.
        case activity(String, since: Date? = nil)
        case waiting
    }

    /// The bottom says what the agent is doing from its first text or tool call.
    /// - Parameter anchorID: The prompt held at the top of the view. It can
    ///   leave the turn's clock out of view above it, so the bottom tells the
    ///   time too.
    func footer(status: AgentThreadStatus, anchorID: String? = nil) -> Footer? {
        guard status.isWorking else { return nil }
        if status == .waiting { return .waiting }
        if liveIDs.isEmpty { return .starting }
        guard let anchorID, case .activity(let name, since: nil)? = activity else { return activity }
        // Look for the clock up to the held prompt, or a pending one's place at the end.
        for message in messages.prefix(while: { $0.id != anchorID }).reversed() {
            if case .working(let start)? = timings[message.id] { return .activity(name, since: start) }
        }
        return activity
    }

    /// What of `reply` sits in its steps, and where the agent woke up again.
    func outline(of reply: TranscriptMessage) -> ReplyOutline {
        ReplyOutline(timing: timings[reply.id],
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
    private nonisolated static func isProgressNote(_ text: String) -> Bool {
        let limit = 400
        guard text.utf8.count <= limit * 4, text.count <= limit, !isMedia(text) else { return false }
        return !text.split(whereSeparator: \.isNewline).contains { line in
            let line = line.drop { $0 == " " || $0 == "\t" }
            let number = line.prefix { $0.isASCII && $0.isNumber }
            return ["#", "|", ">", "```", "~~~", "- ", "* ", "+ "].contains { line.hasPrefix($0) }
                || (!number.isEmpty && [". ", ") "].contains { line.dropFirst(number.count).hasPrefix($0) })
        }
    }

    private nonisolated static func isMedia(_ text: String) -> Bool { text.contains("![") }
}
