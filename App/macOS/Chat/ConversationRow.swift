/// A stable timeline row before and after a locally sent prompt is confirmed.
struct ConversationRow: Identifiable {
  let message: TranscriptMessage
  var pendingPrompt: PendingPrompt?
  /// The prompt waiting for the agent's turn to end, which keeps this row
  /// once the host sends it.
  var queuedPrompt: QueuedPrompt?

  var id: String { message.id }
}

extension ConversationStore {
  func rows(for taskID: String, messages: [TranscriptMessage], queued: [QueuedPrompt]) -> [ConversationRow] {
    let pending = pendingPrompts[taskID] ?? []
    return messages.map { ConversationRow(message: $0) }
      + pending.map { prompt in
        ConversationRow(
          message: TranscriptMessage(
            id: prompt.timelineID, role: .user, blocks: [.text(prompt.text, id: "prompt")]),
          pendingPrompt: prompt
        )
      }
      + queued.map { queued in
        ConversationRow(
          message: TranscriptMessage(
            id: queued.messageID, role: .user,
            blocks: queued.text.isEmpty ? [] : [.text(queued.text, id: "prompt")]),
          queuedPrompt: queued
        )
      }
  }
}
