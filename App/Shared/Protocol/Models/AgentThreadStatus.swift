nonisolated extension AgentThreadStatus {
    /// Whether an agent process is still attached. Providers report a task as
    /// offline once they've released its session, and settling stops it.
    var isLive: Bool { self != .unknown && self != .stopped }

    /// Whether the agent is in a turn, working or waiting on an answer.
    var isWorking: Bool { self == .processing || self == .waiting }
}
