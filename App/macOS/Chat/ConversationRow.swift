/// A stable timeline row before and after a locally sent prompt is confirmed.
struct ConversationRow: Identifiable {
  let message: TranscriptMessage
  var pendingPrompt: PendingPrompt?
  /// The prompt waiting for the agent's turn to end, which keeps this row
  /// once the host sends it.
  var waitingPrompt: WaitingPrompt?

  var id: String { message.id }
}

extension ConversationStore {
  /// The task's messages as laid out by `turns`, then its prompts still on
  /// their way, then the prompt waiting for the turn to end.
  func rows(for taskID: String, turns: ConversationTurns, waiting: WaitingPrompt?) -> [ConversationRow] {
    let pending = pendingPrompts[taskID] ?? []
    return turns.messages.map { ConversationRow(message: $0) }
      + pending.map { prompt in
        ConversationRow(
          message: TranscriptMessage(
            id: prompt.timelineID, role: .user, blocks: [.text(prompt.text, id: "prompt")]),
          pendingPrompt: prompt
        )
      }
      + (waiting.map { waiting in
        [ConversationRow(
          message: TranscriptMessage(
            id: waiting.timelineID, role: .user,
            blocks: waiting.prompt.text.isEmpty ? [] : [.text(waiting.prompt.text, id: "prompt")], images: waiting.prompt.images),
          waitingPrompt: waiting
        )]
      } ?? [])
  }
}
