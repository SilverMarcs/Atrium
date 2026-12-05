/// Where in its project's repository a new task works.
nonisolated enum TaskStartCheckout: String, Codable, Sendable, Hashable {
    /// A new linked worktree on a new branch from the checked-out commit,
    /// which the agent creates and names the way it does on its own.
    case worktree
    /// The project folder as it is.
    case current
}
