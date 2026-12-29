/// Broad, transient activity shared with chat. Tool inputs stay with the provider.
nonisolated enum ToolActivity: String, Codable, Sendable {
    case read, edit, search, web, image, agent
}
