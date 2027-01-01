import Intents

/// Tells iOS a chat was sent to, so the share sheet can suggest it next
/// time. Its conversation is `hostID:taskID`, as in the app's alerts.
enum SharedChatDonation {
    static func donate(_ chat: TaskRef, title: String) async {
        let intent = INSendMessageIntent(
            recipients: nil,
            outgoingMessageType: .outgoingMessageText,
            content: nil,
            speakableGroupName: INSpeakableString(spokenPhrase: title),
            conversationIdentifier: "\(chat.hostID):\(chat.taskID)",
            serviceName: nil,
            sender: nil,
            attachments: nil
        )
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        // A suggestion is a nicety, and sending already succeeded: the sheet
        // waits a moment for Spotlight to take it, and no longer, since
        // Spotlight can leave the donation unanswered.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let waiting = Waiting(continuation)
            interaction.donate { _ in Task { @MainActor in waiting.end() } }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                waiting.end()
            }
        }
    }
}

/// Resumes a continuation once, whichever ends it first.
@MainActor
private final class Waiting {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func end() {
        continuation?.resume()
        continuation = nil
    }
}
