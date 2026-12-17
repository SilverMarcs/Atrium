import AppKit
import SwiftUI

/// Desktop message geometry from the original chat detail, using normalized transcripts.
///
/// Takes only values and compares them, so an update of the timeline (a send,
/// a status change, a streamed reply) updates just the rows whose message
/// changed. What a row does goes through `PromptActions` in the environment.
struct SessionChatMessageRow: View, Equatable {
  let message: TranscriptMessage
  let pendingPrompt: PendingPrompt?
  /// Set on the prompt waiting for the agent's turn to end.
  var queuedPrompt: QueuedPrompt?
  @Environment(\.promptActions) private var actions

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.pendingPrompt == rhs.pendingPrompt && lhs.queuedPrompt == rhs.queuedPrompt
      && lhs.message == rhs.message
  }

  var body: some View {
    switch message.role {
    case .user:
      // A prompt sent from here keeps its pending row's ID once confirmed, so
      // the same bubble shows it throughout and only it can fly in.
      VStack(alignment: .trailing, spacing: 6) {
        UserMessageView(
          text: message.text,
          images: pendingPrompt?.images ?? [],
          imageCount: message.imageCount ?? 0,
          messageID: pendingPrompt == nil ? message.id : nil,
          isFromAgent: message.t3?.attribution != nil || queuedPrompt?.isFromAgent == true,
          flightRowID: message.id)
        if let queuedPrompt {
          QueuedPromptFooter(
            prompt: queuedPrompt,
            edit: { actions.editQueued(queuedPrompt) },
            sendNow: { actions.sendQueuedNow(queuedPrompt) },
            cancel: actions.cancelQueued)
        }
      }
    case .assistant:
      VStack(alignment: .leading, spacing: 8) {
        AssistantMessageView(message: message, fork: message.t3?.forkRunID.map { runID in
          { actions.forkAfter(runID) }
        })
      }
      .contentShape(.rect)
      .transaction { $0.animation = nil }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.trailing, 30)
    }
  }
}

/// What the timeline's prompt bubbles do. Every value compares equal, so the
/// new one the timeline builds on each update doesn't update its rows; the
/// closures reach live state through the references they hold.
struct PromptActions: Equatable {
  var forkAfter: @MainActor (String) -> Void = { _ in }
  /// Takes the queued prompt back into the composer.
  var editQueued: @MainActor (QueuedPrompt) -> Void = { _ in }
  /// Sends the queued prompt now, as a steer.
  var sendQueuedNow: @MainActor (QueuedPrompt) -> Void = { _ in }
  var cancelQueued: @MainActor (String) -> Void = { _ in }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
  @Entry var promptActions = PromptActions()
}
