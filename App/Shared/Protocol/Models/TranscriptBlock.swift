import Foundation

nonisolated enum TranscriptBlock: Codable, Sendable, Hashable, Identifiable {
    /// Markdown written by the user or the agent.
    case text(String, id: String)
    /// A run of consecutive tool calls. Only how many there were and the
    /// latest one are kept, so long tasks stay small on the wire and in memory.
    case tools(count: Int, latest: TranscriptToolCall?, id: String)

    var id: String {
        switch self {
        case .text(_, let id), .tools(_, _, let id): id
        }
    }

    /// The markdown of a text block.
    var text: String? {
        if case .text(let text, _) = self { text } else { nil }
    }

    /// How many calls a tools block stands for.
    var toolCount: Int {
        if case .tools(let count, _, _) = self { count } else { 0 }
    }

    /// The latest call a tools block stands for.
    var latestToolCall: TranscriptToolCall? {
        if case .tools(_, let latest, _) = self { latest } else { nil }
    }

    private enum TextCodingKeys: String, CodingKey {
        case _0 = "text"
        case id
    }
}
