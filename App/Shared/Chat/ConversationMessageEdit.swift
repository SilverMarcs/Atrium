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
    let runID: String
    let queuedImageCount: Int
    var text: String
    var addedImages: [ComposerImage] = []
    private(set) var isSubmitting = false
    private(set) var errorMessage: String?

    init(queued: QueuedPrompt, item: HostTask) {
        host = item.host
        taskID = item.task.id
        messageID = queued.messageID
        runID = queued.runID
        queuedImageCount = queued.imageCount
        text = queued.text
    }

    var canSubmit: Bool {
        !isSubmitting && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || queuedImageCount > 0 || !addedImages.isEmpty)
    }

    func submit() async -> Bool {
        guard canSubmit else { return false }
        isSubmitting = true
        errorMessage = nil
        let replacementText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { isSubmitting = false }
        guard replacementText.utf16.count <= T3ComposerDefaults.inputMaxCharacters else {
            errorMessage = "Shorten this message to \(T3ComposerDefaults.inputMaxCharacters.formatted()) characters."
            return false
        }
        let replacementImages = addedImages.map(\.data)
        do {
            _ = try await host.request(.task(id: taskID, action: .editQueued(
                runID: runID, text: replacementText, images: replacementImages)))
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
