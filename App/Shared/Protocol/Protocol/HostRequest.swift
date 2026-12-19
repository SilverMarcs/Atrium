import Foundation

nonisolated enum HostRequest: Codable, Sendable {
    /// Whether this client is in the foreground and which task it shows.
    case activity(ClientActivity)
    case subscribe(HostTopic)
    case unsubscribe(HostTopic)
    /// Adds folders on the host as one project, the first being its primary
    /// folder. A single folder that's already a project's primary folder
    /// finds that project. Only the host itself may.
    case addWorkspace(paths: [String])
    case workspace(id: UUID, action: WorkspaceAction)
    case command(workspaceID: UUID, commandID: UUID, action: CommandAction)
    case localFile(workspaceID: UUID, request: FileRequest)
}

nonisolated enum WorkspaceAction: Codable, Sendable {
    /// Removes the project from the host, leaving its folder alone. Only the host itself may.
    case remove
    case rename(String)
    case addCommand(title: String, script: String?)
    /// A fresh T3 terminal in this chat's checkout, optionally running a command.
    case newTerminal(taskID: String, script: String? = nil)
    /// Replaces the project's folders, the first becoming its primary one.
    /// Only the host itself may.
    case setFolders([String])
}

nonisolated enum CommandAction: Codable, Sendable {
    case run(taskID: String, activeCommandID: UUID?)
    /// Interrupts the running command, then terminates and kills it if it's
    /// asked again while it keeps running.
    case stop
    case clear
    case update(title: String, script: String?)
    case move(toIndex: Int)
    case remove
}
