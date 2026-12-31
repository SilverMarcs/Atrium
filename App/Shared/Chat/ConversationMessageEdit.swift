import Foundation
import Observation

/// An edit is local until submission; cancellation never touches provider history or the composer.
@MainActor
@Observable
final class ConversationMessageEdit: Identifiable {
    let id = UUID()
    let host: HostClient
    let taskID: String
    let messageID: String
    let target: String
    let images: [Data]
    /// The prompt's files, which go with the edited text as they are.
    let filePaths: [String]
    var text: String
    var addedImages: [ComposerImage] = []
    private(set) var isSubmitting = false
    private(set) var errorMessage: String?

    init?(message: TranscriptMessage, item: HostTask) {
        guard let target = message.editTarget else { return nil }
        host = item.host
        taskID = item.task.id
        messageID = message.id
        self.target = target
        images = message.previewSlots
        let attached = PromptReference.files(in: message.text)
        filePaths = attached.paths
        text = attached.text
    }

    var canSubmit: Bool {
        !isSubmitting && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
            || !addedImages.isEmpty || !filePaths.isEmpty)
            && host.task(taskID)?.actions.contains(.editMessage) == true
            && host.conversations.pendingPrompts[taskID]?.isEmpty != false
    }

    func submit(send: (String, [Data]) -> Void) async -> Bool {
        guard canSubmit else { return false }
        isSubmitting = true
        errorMessage = nil
        let replacementText = PromptReference.prompt(text.trimmingCharacters(in: .whitespacesAndNewlines), attaching: filePaths)
        let replacementImages = addedImages.map(\.data)
        defer { isSubmitting = false }
        do {
            let originalImages = try await host.rewind(taskID, before: target)
            send(replacementText, originalImages + replacementImages)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
