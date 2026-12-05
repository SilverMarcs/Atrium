import Foundation

/// One turn of a task's conversation, normalized from each agent's own history
/// so both apps render every provider the same way.
nonisolated struct TranscriptMessage: Codable, Sendable, Hashable, Identifiable {
    enum Role: String, Codable, Sendable {
        case user
        case assistant
    }

    var id: String
    var role: Role
    /// In the order the agent produced them, so text and tool runs interleave correctly.
    var blocks: [TranscriptBlock]
    /// The provider finished this turn with a final answer, including when a
    /// steer split it into several messages. Nil for unclassified history.
    var hasTurnAnswer: Bool? = nil
    /// Small previews, rather than full image payloads, for local and companion
    /// history. `HostRequest.promptImage` fetches each one as it was sent.
    var images: [Data]? = nil
    /// Present a question response as a question and answer within its bubble.
    var questionAnswers: [TranscriptQuestionAnswer]? = nil
    /// Provider-native rewind boundary. Nil for messages that cannot be edited independently.
    var editTarget: String? = nil
    /// Sent while the agent was working, so it joined that turn rather than starting one.
    var isSteer: Bool = false
    /// Set on a reply the agent started on its own, woken by work it left
    /// running, such as a background command or a subagent finishing after
    /// its turn ended.
    var isWake: Bool = false
    /// Set on a user message another agent wrote, rather than the user.
    var relay: TranscriptRelay? = nil

    /// Whether a turn starts here: at a prompt that isn't a steer, or at a
    /// reply the agent woke up to without one.
    var startsTurn: Bool { role == .user ? !isSteer : isWake }

    /// The message's text blocks, one per line.
    var text: String { blocks.compactMap(\.text).joined(separator: "\n") }
}
