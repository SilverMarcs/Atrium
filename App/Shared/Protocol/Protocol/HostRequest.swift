import Foundation

nonisolated enum HostRequest: Codable, Sendable {
    /// Whether this client is in the foreground and which task it shows.
    case activity(ClientActivity)
    case subscribe(HostTopic)
    case unsubscribe(HostTopic)
    #if os(macOS)
    /// Adds folders on the host as one project, the first being its primary
    /// folder. A single folder that's already a project's primary folder
    /// finds that project. Only the host itself may.
    case addWorkspace(paths: [String])
    #endif
    case workspace(id: UUID, action: WorkspaceAction)
    case command(workspaceID: UUID, commandID: UUID, action: CommandAction)
    case localFile(workspaceID: UUID, request: FileRequest)
}

nonisolated enum WorkspaceAction: Codable, Sendable {
    #if os(macOS)
    /// Removes the project from the host, leaving its folder alone. Only the host itself may.
    case remove
    #endif
    case addCommand(title: String, script: String?)
    /// Runs a one-off script in `directory`, a folder of the project or of a
    /// linked worktree of it, in one of the project's terminals: a command
    /// with no script of its own that isn't running, or a new one. Replies
    /// `.command` with the terminal's ID.
    case runInTerminal(directory: String, script: String)
    /// One of the project's terminals to type into: one that isn't running,
    /// or a new one. Replies `.command` with its ID.
    case idleTerminal
    #if os(macOS)
    /// Replaces the project's folders, the first becoming its primary one.
    /// Only the host itself may.
    case setFolders([String])
    #endif
}

nonisolated enum CommandAction: Codable, Sendable {
    /// Runs the command's saved script, or `script` once in its place, in
    /// `directory`: the project folder, or the same folder in a linked worktree
    /// of its repository that the client shows. A running command restarts.
    case run(directory: String, script: String? = nil)
    /// Interrupts the running command, then terminates and kills it if it's
    /// asked again while it keeps running.
    case stop
    case clear
    case update(title: String, script: String?)
    case move(toIndex: Int)
    case remove
}
