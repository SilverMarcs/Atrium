import SwiftUI

/// The prompt waiting for the agent's turn to end, at the end of the timeline.
struct QueuedPromptView: View {
    let prompt: QueuedPrompt
    let item: HostTask
    @Environment(TaskComposer.self) private var composer

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            UserMessageView(text: prompt.text, isFromAgent: prompt.isFromAgent)
            QueuedPromptFooter(
                prompt: prompt,
                edit: { composer.editQueuedPrompt(prompt, of: item) },
                sendNow: { composer.sendQueuedPromptNow(prompt, of: item) },
                cancel: { item.host.cancelQueued($0, in: item.task.id) })
        }
    }
}
