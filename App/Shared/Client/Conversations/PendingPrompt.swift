import Foundation

/// A prompt sent from this device that the task's transcript doesn't show yet,
/// drawn at the end of the timeline until it does. It shows as soon as it's
/// sent, before any work this device does to send it.
nonisolated struct PendingPrompt: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// This device is still getting it ready, and the host hasn't got it.
        case preparing(Preparation)
        /// On its way to the host.
        case sending
        /// The host took it; it stays until the transcript shows it.
        case sent
        /// The host didn't take it, for this reason. It stays where it was
        /// sent until it's sent again or taken back to edit.
        case failed(String)
    }

    /// What this device does before the host can take a prompt.
    enum Preparation: Equatable, Sendable {
        /// Dictation recorded with it becomes text.
        case transcribing
        /// Files attached to it go to the host.
        case uploading
        /// The conversation is taken back to the message it replaces.
        case rewinding
        /// It's taken out of the host's queue to be sent now.
        case takingFromQueue
        /// An earlier prompt is still being prepared, and goes first.
        case waiting
    }

    /// Also the prompt's key, so the host can't prompt the agent with it twice.
    /// A queued prompt's, once its host sends it, so it keeps its bubble.
    var id = UUID()
    var text: String
    /// Attached images, as the JPEG data sent to the host.
    var images: [Data] = []
    var state: State = .sending
    /// The newest user message in the transcript when it started on its way.
    var anchorUserMessageID: String?
    /// How many user messages the transcript will hold after the anchor once
    /// it shows this prompt, which is how it's recognized there. Counting from
    /// the anchor rather than from the start keeps working once older
    /// messages drop out of the transcript's window, as they do on every new
    /// message in a long conversation. Set once it starts on its way.
    var expectedUserMessagesAfterAnchor = 0
    /// Sent a while ago to an agent still working, which hasn't taken it yet.
    /// It goes once the agent stops.
    var isOverdue = false
    /// Sent while the agent was working, so it joins that turn.
    var isSteer = false
    /// The timeline row of the message an edit replaces. It and the conversation after it are
    /// hidden while the host takes them back.
    var replacedMessageID: String?

    /// Whether the host has it, or it's on its way there, so the transcript
    /// can show it. Only such a prompt has an anchor.
    var isDelivering: Bool { state == .sending || state == .sent }

    var preparation: Preparation? { if case .preparing(let preparation) = state { preparation } else { nil } }
    var isPreparing: Bool { preparation != nil }

    var failure: String? { if case .failed(let reason) = state { reason } else { nil } }

    /// The timeline keeps this row ID when the transcript confirms the prompt.
    var timelineID: String { Self.timelineID(id) }

    /// A queued prompt's row takes the ID its pending prompt will have once
    /// the host sends it.
    static func timelineID(_ id: UUID) -> String { "pending-\(id.uuidString)" }
}

/// The prompt waiting for the agent's turn to end, as the timeline shows it.
nonisolated struct WaitingPrompt: Identifiable, Equatable, Sendable {
    var prompt: QueuedPrompt
    /// What this device still does before the host has all of it. Until then
    /// it can't be edited or sent now.
    var preparation: PendingPrompt.Preparation?

    var id: UUID { prompt.id }
    var timelineID: String { PendingPrompt.timelineID(id) }
}

extension [PendingPrompt] {
    /// Those still on their way, leaving out any the host didn't take, which
    /// wait at the end to be sent again and don't start a turn.
    var inFlight: [PendingPrompt] { filter { $0.failure == nil } }
}
