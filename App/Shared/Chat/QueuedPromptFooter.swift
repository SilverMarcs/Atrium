import SwiftUI

struct QueuedPromptFooter: View {
    let prompt: QueuedPrompt
    let edit: () -> Void
    let sendNow: () -> Void
    let cancel: (String) -> Void
    @State private var isConfirmingSend = false

    var body: some View {
        HStack {
            if prompt.imageCount > 0 {
                Label(String(prompt.imageCount), systemImage: "photo").foregroundStyle(.secondary)
            }
            if !prompt.isFromAgent && prompt.canSendNow {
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
                    Text("This will ask the agent to take this message now.")
                }
            } else {
                Image(systemName: "clock")
                    .foregroundStyle(.tertiary)
                    .help("Sends when the agent’s turn ends")
                    .accessibilityLabel("Queued")
            }
            if !prompt.isFromAgent {
                Button("Remove from Queue", systemImage: "xmark") { cancel(prompt.runID) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove from queue")
                Button("Edit", systemImage: "pencil", action: edit)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .disabled(prompt.editBlocked != nil)
                    .help(prompt.editBlocked ?? "Edit")
            }
        }
        .font(.caption)
        .padding(.trailing, 8)
    }
}
