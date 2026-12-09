import SwiftUI

/// One message of a task's transcript: the user's prompt, or the agent's reply.
struct TranscriptMessageRow: View {
    let message: TranscriptMessage
    let isStreaming: Bool
    /// A finished reply's progress notes, which sit in its steps.
    let progressIDs: Set<String>
    var edit: PromptAction?
    var fork: PromptAction?
    /// Forks the chat through a finished reply.
    var forkReply: (() -> Void)?

    var body: some View {
        switch message.role {
        case .user:
            UserMessageView(
                text: message.text,
                questionAnswers: message.questionAnswers,
                images: message.images ?? [],
                messageID: message.id,
                isFromAgent: message.relay != nil,
                edit: edit,
                fork: fork,
                sendFlight: { [id = message.id] in $0.flight(forConfirmed: id) }
            )
        case .assistant:
            AssistantMessageView(blocks: message.blocks, isStreaming: isStreaming, progressIDs: progressIDs, fork: forkReply)
        }
    }
}
