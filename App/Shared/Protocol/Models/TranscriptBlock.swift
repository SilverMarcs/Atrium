import Foundation

nonisolated enum TranscriptBlock: Codable, Sendable, Hashable, Identifiable {
    /// What happened to the conversation at some point of a reply.
    enum Event: String, Codable, Sendable {
        /// The agent was stopped before it finished.
        case stopped
        /// The agent's context was full, so it went on from a summary of it.
        case compacted
    }

    /// The provider's distinction between progress and answer content. Nil on
    /// older messages and providers that don't classify their text.
    enum Phase: String, Codable, Sendable {
        case commentary
        case partialAnswer = "partial_answer"
        case finalAnswer = "final_answer"
    }

    /// Markdown written by the user or the agent.
    case text(String, id: String, phase: Phase? = nil)
    /// A run of consecutive tool calls. Only how many there were and the
    /// latest one are kept, so long tasks stay small on the wire and in memory.
    case tools(count: Int, latest: TranscriptToolCall?, id: String)
    /// A page the agent showed with the `show_page` tool, or in older chats
    /// wrote in its reply as an `atrium-page` block.
    case page(TranscriptPage, id: String)
    /// One of the agent's subagents reporting back while the agent worked.
    /// Only who it was is kept: what it said is the agent's input, not its reply.
    case report(TranscriptRelay.Sender, id: String)
    /// Something that happened to the conversation, which neither side wrote.
    case event(Event, id: String)

    var id: String {
        switch self {
        case .text(_, let id, _), .tools(_, _, let id), .page(_, let id), .report(_, let id), .event(_, let id): id
        }
    }

    /// The markdown of a text block.
    var text: String? {
        if case .text(let text, _, _) = self { text } else { nil }
    }

    var phase: Phase? {
        if case .text(_, _, let phase) = self { phase } else { nil }
    }

    /// How many calls a tools block stands for.
    var toolCount: Int {
        if case .tools(let count, _, _) = self { count } else { 0 }
    }

    /// The latest call a tools block stands for.
    var latestToolCall: TranscriptToolCall? {
        if case .tools(_, let latest, _) = self { latest } else { nil }
    }

    /// The page a page block shows.
    var page: TranscriptPage? {
        if case .page(let page, _) = self { page } else { nil }
    }

    /// The agent a report block names.
    var reporter: TranscriptRelay.Sender? {
        if case .report(let agent, _) = self { agent } else { nil }
    }

    var event: Event? {
        if case .event(let event, _) = self { event } else { nil }
    }

    private enum TextCodingKeys: String, CodingKey {
        case _0 = "text"
        case id
        case phase
    }

    private enum PageCodingKeys: String, CodingKey {
        case _0 = "page"
        case id
    }

    private enum ReportCodingKeys: String, CodingKey {
        case _0 = "agent"
        case id
    }

    private enum EventCodingKeys: String, CodingKey {
        case _0 = "event"
        case id
    }
}

nonisolated extension [TranscriptBlock] {
    /// Counts a tool call into the run it continues, or starts a run after text.
    mutating func appendToolCall(_ call: TranscriptToolCall?, id: String) {
        if case .tools(let count, _, let runID)? = last {
            self[endIndex - 1] = .tools(count: count + 1, latest: call, id: runID)
        } else {
            append(.tools(count: 1, latest: call, id: id))
        }
    }
}
