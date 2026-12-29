/// Where in its project's repository a new task works.
nonisolated enum TaskStartCheckout: String, Codable, Sendable, Hashable {
    /// A new linked worktree on a new branch from the checked-out commit.
    case worktree
    /// The project folder as it is.
    case current
}
