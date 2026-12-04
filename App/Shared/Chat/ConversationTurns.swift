import Foundation

/// A conversation's messages grouped by turn. A steer, a prompt sent while the
/// agent works, joins the turn it was sent into rather than starting one. A
/// reply the agent woke up to on its own starts one, without a prompt.
///
/// While a turn runs, its messages stay in the order they happened and all of
/// its replies show their work. Once it ends, for an agent whose replies
/// fold, its steers move up under the prompt that started it and its replies
/// become one, so the turn folds like any other.
struct ConversationTurns {
    /// Finished turns, folded where replies fold, then the running turn as it happened.
    let messages: [TranscriptMessage]
    /// The running turn's replies.
    let liveIDs: Set<String>
    /// The call the running turn's reply ended with, while nothing came after
    /// it: no note since, and no prompt on its way.
    let latestToolCall: TranscriptToolCall?

    init(messages: [TranscriptMessage], pendingPrompts: [PendingPrompt], status: AgentThreadStatus, foldsReplies: Bool) {
        // A prompt on its way that isn't a steer starts a new turn, so the one
        // before it has finished, even once the agent starts on that prompt.
        let isRunning = (status == .processing || status == .waiting)
            && !pendingPrompts.contains { !$0.isSteer }
        let start = isRunning ? messages.lastIndex(where: \.startsTurn) ?? 0 : messages.endIndex
        let running = messages[start...]
        self.messages = foldsReplies ? Self.fold(messages[..<start]) + running : messages
        liveIDs = Set(running.filter { $0.role == .assistant }.map(\.id))
        latestToolCall = isRunning && pendingPrompts.isEmpty && running.last?.role == .assistant
            ? running.last?.blocks.last?.latestToolCall : nil
    }

    private static func fold(_ messages: ArraySlice<TranscriptMessage>) -> [TranscriptMessage] {
        var folded: [TranscriptMessage] = []
        // Where the current turn's reply is, once it has one.
        var reply: Int?
        for message in messages {
            switch message.role {
            case .user where message.isSteer:
                guard let index = reply else {
                    folded.append(message)
                    continue
                }
                folded.insert(message, at: index)
                reply = index + 1
            case .user:
                folded.append(message)
                reply = nil
            case .assistant:
                if let reply, !message.isWake {
                    folded[reply].blocks += message.blocks
                } else {
                    folded.append(message)
                    reply = folded.count - 1
                }
            }
        }
        return folded
    }
}
