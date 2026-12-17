import Foundation

/// State a client wants pushed to it. Subscribing sends the current state;
/// the host then sends changes until the client unsubscribes or disconnects.
nonisolated enum HostTopic: Codable, Sendable, Hashable {
    case workspaceMetadata
    /// A task's conversation.
    case transcript(taskID: String)
    case git(GitScope)
    case commands(workspaceID: UUID)
    /// What one of a project's saved commands printed.
    case commandOutput(workspaceID: UUID, commandID: UUID)
    /// One folder's entries, watched on the host.
    case directory(workspaceID: UUID, path: String)
    /// Changes to one file, watched on the host.
    case file(workspaceID: UUID, path: String)
    /// The host's remote access and paired devices, for its own Mac only.
    case remoteAccess

    // Keep existing companions' wire spelling for the native metadata feed.
    private enum CodingKeys: String, CodingKey {
        case workspaceMetadata = "tasks"
        case transcript, git, commands, commandOutput, directory, file, remoteAccess
    }
}

/// Which checkouts a project's Git status covers: each repository in the
/// project, seen through the linked worktree a client chose for it, if any.
nonisolated struct GitScope: Codable, Sendable, Hashable {
    var workspaceID: UUID
    /// Main checkout root → linked worktree root.
    var worktrees: [URL: URL] = [:]
}

nonisolated extension URL {
    /// The path as hosts and clients spell it: without percent encoding or a
    /// trailing slash, so a folder's path is the same however its URL was made.
    var filePath: String {
        let path = path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Whether this folder is `url` or one of its ancestors, by path alone.
    func contains(_ url: URL) -> Bool {
        let parent = standardizedFileURL.pathComponents
        let child = url.standardizedFileURL.pathComponents
        return child.count >= parent.count && zip(parent, child).allSatisfy(==)
    }
}
