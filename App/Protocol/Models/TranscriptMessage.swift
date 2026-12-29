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
    /// Upright pixel sizes keyed by the host paths in the original Markdown.
    /// Optional for older peers, remote URLs and media already sized in titles.
    var mediaSizes: [String: CGSize]? = nil

    mutating func appendReply(_ other: Self) {
        blocks += other.blocks
        turnEndedAt = other.turnEndedAt
        lastToolKind = other.lastToolKind ?? lastToolKind
        if let sizes = other.mediaSizes {
            mediaSizes = (mediaSizes ?? [:]).merging(sizes) { _, new in new }
        }
    }

    /// Inline previews from older hosts.
    var images: [Data]? = nil
    /// Saved prompts carry positions only. Pending prompts and legacy peers
    /// may still carry preview data.
    var imageCount: Int? = nil
    var attachmentCount: Int { images?.count ?? imageCount ?? 0 }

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

    /// Turn boundaries when known. The opening prompt (or wake) carries the
    /// start and the final reply carries the end, even across a steer.
    var turnStartedAt: Date?
    var turnEndedAt: Date?
    /// The kind of tool the agent used last, while its turn runs. It stands until
    /// the next one: calls often finish too fast to see.
    var lastToolKind: ToolActivity?

    /// Whether a turn starts here: at a prompt that isn't a steer, or at a
    /// reply the agent woke up to without one.
    var startsTurn: Bool { role == .user ? !isSteer : isWake }

    /// The message's text blocks, one per line.
    var text: String { blocks.compactMap(\.text).joined(separator: "\n") }
}
