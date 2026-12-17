import SwiftUI

/// One message of a task's transcript: the user's prompt, or the agent's reply.
struct TranscriptMessageRow: View {
    let message: TranscriptMessage
    /// Forks the chat through a finished reply.
    var forkReply: (() -> Void)?

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(
                text: message.text,
                imageCount: message.imageCount ?? 0,
                messageID: message.id,
                isFromAgent: message.t3?.attribution != nil,
                sendFlight: { [id = message.id] in $0.flight(forConfirmed: id) }
            )
        case .assistant:
            AssistantMessageView(message: message, fork: forkReply)
        }
    }
}
