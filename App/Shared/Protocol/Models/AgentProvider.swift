import Foundation

nonisolated enum AgentProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case claude
    case antigravity

    var id: String { rawValue }
    var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .antigravity: "Antigravity"
        }
    }

    /// Whether a finished reply folds the notes before its closing text into
    /// its steps. Claude's replies keep every note, as Claude itself shows them.
    var foldsReplies: Bool { self != .claude }
}
