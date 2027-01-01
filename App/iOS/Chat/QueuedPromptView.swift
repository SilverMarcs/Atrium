import SwiftUI

/// The prompt waiting for the agent's turn to end, at the end of the timeline.
struct QueuedPromptView: View {
    let waiting: WaitingPrompt
    let item: HostTask
    @Environment(TaskComposer.self) private var composer

    var body: some View {
        VStack(alignment: .trailing, spacing: PendingPromptFooter.gap) {
            UserMessageView(text: waiting.prompt.text, images: waiting.prompt.images, isFromAgent: waiting.prompt.isFromAgent,
                            placeholder: waiting.preparation?.placeholder)
            QueuedPromptFooter(
                waiting: waiting,
                edit: { composer.editQueuedPrompt(of: item) },
                sendNow: { composer.sendQueuedPromptNow(of: item) })
        }
    }
}

/// A prompt sent from here that the transcript doesn't show yet, with what
/// it's waiting for or why it wasn't sent.
struct PendingPromptRow: View {
    let prompt: PendingPrompt
    let item: HostTask

    var body: some View {
        VStack(alignment: .trailing, spacing: PendingPromptFooter.gap) {
            UserMessageView(text: prompt.text, images: prompt.images, flightRowID: prompt.timelineID,
                            placeholder: prompt.preparation?.placeholder)
            if PendingPromptFooter.hasContent(prompt) {
                PendingPromptFooter(
                    prompt: prompt,
                    retry: { item.host.retryPrompt(prompt.id, in: item.task.id) },
                    edit: { item.host.conversations.giveBack(prompt.id, in: item.task.id) })
            }
        }
    }
}
