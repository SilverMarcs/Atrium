import AppKit
import SwiftUI

/// One message row of the Mac chat timeline.
///
/// Takes only values and compares them, so an update of the timeline (a send,
/// a status change, a streamed reply) updates just the rows whose message
/// changed. What a row does goes through `PromptActions` in the environment.
struct SessionChatMessageRow: View, Equatable {
  let message: TranscriptMessage
  let isStreaming: Bool
  let isReading: Bool
  let outline: ReplyOutline
  /// A prompt in the transcript the agent can rewind or fork at; pending ones can't be yet.
  let isRewindable: Bool
  let pendingPrompt: PendingPrompt?
  /// Set on the prompt waiting for the agent's turn to end.
  var waitingPrompt: WaitingPrompt?
  /// Where a fork through this reply ends, for a finished reply that can be forked.
  var replyFork: ReplyForkPoint?
  @Environment(\.promptActions) private var actions

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.isStreaming == rhs.isStreaming && lhs.isReading == rhs.isReading
      && lhs.outline == rhs.outline && lhs.isRewindable == rhs.isRewindable
      && lhs.pendingPrompt == rhs.pendingPrompt && lhs.waitingPrompt == rhs.waitingPrompt
      && lhs.replyFork == rhs.replyFork && lhs.message == rhs.message
  }

  var body: some View {
    switch message.role {
    case .user:
      // A prompt sent from here keeps its pending row's ID once confirmed, so
      // the same bubble shows it throughout and only it can fly in.
      VStack(alignment: .trailing, spacing: PendingPromptFooter.gap) {
        UserMessageView(
          text: message.text,
          questionAnswers: message.questionAnswers,
          images: pendingPrompt?.images ?? message.previewSlots,
          messageID: pendingPrompt == nil ? message.id : nil,
          isFromAgent: message.relay != nil || waitingPrompt?.prompt.isFromAgent == true,
          edit: isRewindable ? PromptAction(isEnabled: { [message] in actions.isEditEnabled(message.id) }, perform: { [message] in actions.edit(message) }) : nil,
          fork: isRewindable ? PromptAction(isEnabled: actions.isForkEnabled, perform: { [message] in actions.fork(message) }) : nil,
          flightRowID: message.id.hasPrefix("pending-") ? message.id : nil,
          placeholder: (pendingPrompt?.preparation ?? waitingPrompt?.preparation)?.placeholder)
        if let pendingPrompt, PendingPromptFooter.hasContent(pendingPrompt) {
          PendingPromptFooter(
            prompt: pendingPrompt,
            retry: { [id = pendingPrompt.id] in actions.retryPending(id) },
            edit: { [id = pendingPrompt.id] in actions.editPending(id) })
        }
        if let waitingPrompt {
          QueuedPromptFooter(waiting: waitingPrompt, edit: actions.editQueued, sendNow: actions.sendQueuedNow)
        }
      }
    case .assistant:
      VStack(alignment: .leading, spacing: 8) {
        AssistantMessageView(
          blocks: message.blocks, isStreaming: isStreaming, outline: outline, isReading: isReading,
          fork: replyFork.map { point in { actions.forkAfter(point) } })
          .transformEnvironment(\.chatMedia) { $0?.sizes = message.mediaSizes ?? [:] }
      }
      .contentShape(.rect)
      .transaction { if !$0.foldsReplyNotes { $0.animation = nil } }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.trailing, 30)
    }
  }
}

/// What the timeline's prompt bubbles do. Every value compares equal, so the
/// new one the timeline builds on each update doesn't update its rows; the
/// closures reach live state through the references they hold.
struct PromptActions: Equatable {
  var isEditEnabled: @MainActor (_ messageID: String) -> Bool = { _ in false }
  var edit: @MainActor (TranscriptMessage) -> Void = { _ in }
  var isForkEnabled: @MainActor () -> Bool = { false }
  var fork: @MainActor (TranscriptMessage) -> Void = { _ in }
  /// Forks the chat through a finished reply.
  var forkAfter: @MainActor (ReplyForkPoint) -> Void = { _ in }
  /// Takes the queued prompt back into the composer.
  var editQueued: @MainActor () -> Void = {}
  /// Sends the queued prompt now, as a steer.
  var sendQueuedNow: @MainActor () -> Void = {}
  /// Sends again a prompt the host didn't take.
  var retryPending: @MainActor (PendingPrompt.ID) -> Void = { _ in }
  /// Takes a prompt the host didn't take back into the composer.
  var editPending: @MainActor (PendingPrompt.ID) -> Void = { _ in }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// The menu bar's Edit Last Message: the newest prompt bubble's Edit action.
/// Compares by the prompt, so the chat's updates leave the menu alone until a
/// different prompt becomes the latest.
struct LatestPromptEdit: Equatable {
  let messageID: String
  let perform: @MainActor () -> Void

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.messageID == rhs.messageID }
}

extension EnvironmentValues {
  @Entry var promptActions = PromptActions()
}
