import SwiftUI

/// Under a queued prompt's bubble: a clock saying it waits for the agent's
/// turn to end and offers to send it now, and Edit, which takes it back into
/// the composer. Another agent's has neither action: only it can change it.
struct QueuedPromptFooter: View {
    let waiting: WaitingPrompt
    let edit: () -> Void
    let sendNow: () -> Void
    @State private var isConfirmingSend = false

    private var requiresReview: Bool { waiting.prompt.requiresReview == true }
    /// Only the user's own, once the host has all of it.
    private var canChange: Bool { !waiting.prompt.isFromAgent && waiting.preparation == nil }

    var body: some View {
        HStack {
            if let caption = waiting.preparation?.caption {
                Text(caption)
                    .foregroundStyle(.secondary)
            }
            if requiresReview {
                Text("Delivery unconfirmed. Check before resending.")
                    .foregroundStyle(.secondary)
            }
            if canChange {
                Button("Send Queued Message Now", systemImage: "clock") {
                    isConfirmingSend = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help("Send queued message now")
                .alert("Send queued message now?", isPresented: $isConfirmingSend) {
                    Button("Send Now", action: sendNow)
                    Button("Cancel", role: .cancel) { }
                } message: {
                    if requiresReview {
                        Text("The agent may have received this message. Sending again could duplicate it.")
                    } else {
                        Text("This will join the agent’s current turn instead of waiting for it to end.")
                    }
                }
            } else if !requiresReview {
                Image(systemName: "clock")
                    .foregroundStyle(.tertiary)
                    .help("Sends when the agent’s turn ends")
                    .accessibilityLabel("Queued")
            }
            if canChange {
                Button("Edit", systemImage: "pencil", action: edit)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Edit")
            }
        }
        .font(.caption)
        .padding(.trailing, 8)
    }
}
