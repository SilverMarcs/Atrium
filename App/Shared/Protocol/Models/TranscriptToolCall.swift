import Foundation

/// A tool call as its provider named it, with one short argument, such as
/// the command it ran or the file it read.
nonisolated struct TranscriptToolCall: Codable, Sendable, Hashable {
    var name: String
    var argument: String?
    /// Matches a Codex subagent to its later report, even if the host renames it.
    var agentSessionID: String?
    /// Older hosts grouped unrelated calls together. Their last call can
    /// describe live activity, but cannot identify the whole run.
    var groupedByKind: Bool? = true

    enum Kind {
        case command, read, edit, search, web, image, agent, other
    }

    var kind: Kind {
        switch name {
        case "commandExecution", "Bash", "run_command", "exec_command": .command
        case "Read", "view_file", "read_file": .read
        case "fileChange", "Edit", "MultiEdit", "Write", "edit_file", "write_file",
             "replace_file_content", "multi_replace_file_content", "write_to_file": .edit
        case "Grep", "Glob", "grep_search", "find_by_name": .search
        case "webSearch", "WebSearch", "search_web": .web
        case "imageView", "view_image": .image
        case "subAgentActivity", "spawnAgent", "Agent", "Task": .agent
        default: .other
        }
    }

    func kind(forCount count: Int) -> Kind {
        count == 1 || groupedByKind == true ? kind : .other
    }

    /// Keep each agent and its identity. Unrecognized tools can still form a run.
    static func canGroup(_ first: Self?, _ next: Self?) -> Bool {
        first?.kind != .agent && first?.kind == next?.kind && first?.groupedByKind == next?.groupedByKind
    }
}
