import Foundation

/// A background shell session currently running under one of a host's agents.
nonisolated struct WireBackgroundSession: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var provider: AgentProvider
    /// The Diffs task ID (`"<provider>:<sessionID>"`) that started it.
    var taskID: String
    /// The transcript tool call that launched this session, when known.
    var stepID: String?
    /// Agent-provided name or description, or a concise summary of the command.
    var title: String
    /// The shell command running in the background.
    var command: String
    /// Working directory where the background session runs.
    var directory: String
    /// When the background session started, if known.
    var startedAt: Date?
    /// Whether its provider can stop this one shell on its own.
    var canStop: Bool

    init(
        id: String,
        provider: AgentProvider,
        taskID: String,
        stepID: String? = nil,
        title: String,
        command: String,
        directory: String,
        startedAt: Date? = nil,
        canStop: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.taskID = taskID
        self.stepID = stepID
        self.title = title
        self.command = command
        self.directory = directory
        self.startedAt = startedAt
        self.canStop = canStop
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        provider = try container.decode(AgentProvider.self, forKey: .provider)
        taskID = container.lenient(.taskID, or: "")
        stepID = container.lenient(.stepID, or: nil)
        title = container.lenient(.title, or: "")
        command = container.lenient(.command, or: "")
        directory = container.lenient(.directory, or: "")
        startedAt = container.lenient(.startedAt, or: nil)
        canStop = container.lenient(.canStop, or: false)
    }
}
