/// Broad, transient activity shared with chat. Tool inputs stay with the provider.
nonisolated enum ToolActivity: String, Codable, Sendable {
    case read, edit, search, web, image, agent, command
    case build, test, install, git, wait, browse, simulator, computer, plan
    /// Any other tool, including kinds a newer host knows.
    case tool

    init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .tool
    }
}
