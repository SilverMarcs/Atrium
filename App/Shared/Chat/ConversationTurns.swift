import Foundation

/// A conversation's messages grouped by turn. A steer, a prompt sent while the
/// agent works, joins the turn it was sent into rather than starting one. A
/// reply the agent woke up to on its own, such as when a background command
/// or a subagent finishes after its turn ended, starts one without a prompt,
/// and continues the reply before it as one message.
///
/// Messages stay in the order they happened. Live replies show their progress;
/// finished replies keep it in their steps.
struct ConversationTurns {
    let messages: [TranscriptMessage]
    /// The running turn's replies.
    let liveIDs: Set<String>
    /// The call the running turn's reply ended with, while nothing came after
    /// it: no note since, and no prompt on its way.
    let latestToolCall: TranscriptToolCall?

    init(messages: [TranscriptMessage], pendingPrompts: [PendingPrompt], status: AgentThreadStatus) {
        // A prompt on its way that isn't a steer starts a new turn, so the one
        // before it has finished, even once the agent starts on that prompt.
        let isRunning = (status == .processing || status == .waiting)
            && !pendingPrompts.contains { !$0.isSteer }
        let start = isRunning ? messages.lastIndex(where: \.startsTurn) ?? 0 : messages.endIndex
        let running = messages[start...]
        var liveIDs = Set(running.filter { $0.role == .assistant }.map(\.id))
        self.messages = Self.joiningWakes(messages, liveIDs: &liveIDs)
        self.liveIDs = liveIDs
        latestToolCall = isRunning && pendingPrompts.isEmpty && running.last?.role == .assistant
            ? running.last?.blocks.last?.latestToolCall : nil
    }

    /// Appends each reply the agent woke up to onto the reply before it,
    /// which runs again while it does.
    private static func joiningWakes(_ messages: [TranscriptMessage], liveIDs: inout Set<String>) -> [TranscriptMessage] {
        var joined: [TranscriptMessage] = []
        for message in messages {
            guard message.isWake, joined.last?.role == .assistant else {
                joined.append(message)
                continue
            }
            joined[joined.count - 1].blocks += message.blocks
            joined[joined.count - 1].hasTurnAnswer = message.hasTurnAnswer
            if liveIDs.remove(message.id) != nil { liveIDs.insert(joined[joined.count - 1].id) }
        }
        return joined
    }
}
