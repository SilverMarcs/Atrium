import SwiftUI

/// One message of a task's transcript: the user's prompt, or the agent's reply.
struct TranscriptMessageRow: View {
    let message: TranscriptMessage
    let isStreaming: Bool
    let outline: ReplyOutline
    let isReading: Bool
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
                images: message.previewSlots,
                messageID: message.id,
                isFromAgent: message.relay != nil,
                edit: edit,
                fork: fork,
                flightRowID: message.id.hasPrefix("pending-") ? message.id : nil
            )
        case .assistant:
            AssistantMessageView(blocks: message.blocks, isStreaming: isStreaming, outline: outline, isReading: isReading, fork: forkReply)
                .transformEnvironment(\.chatMedia) { $0?.sizes = message.mediaSizes ?? [:] }
        }
    }
}
