import Foundation
import Observation

/// An edit is local until it's sent; cancellation never touches provider
/// history or the composer. Once sent, its prompt shows in place of the
/// message and what followed it while the host rewinds to it.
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
        (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
            || !addedImages.isEmpty || !filePaths.isEmpty) && canReplace
    }

    /// Whether the agent can take the message back now, with nothing else
    /// on its way.
    var canReplace: Bool {
        host.task(taskID)?.actions.contains(.editMessage) == true
            && host.conversations.pendingPrompts[taskID]?.inFlight.isEmpty != false
    }

    /// The edited prompt, with the original's files.
    var replacementText: String {
        PromptReference.prompt(text.trimmingCharacters(in: .whitespacesAndNewlines), attaching: filePaths)
    }

    /// Takes the conversation back to before the message, for its
    /// replacement to be sent. One that fails says why when the edit is
    /// put back in the composer.
    /// - Returns: The original's images, as they were sent.
    func rewind() async throws -> [Data] {
        errorMessage = nil
        do {
            return try await host.rewind(taskID, before: target)
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }
}
