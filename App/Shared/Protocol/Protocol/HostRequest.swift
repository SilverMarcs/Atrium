import Foundation

nonisolated enum HostRequest: Codable, Sendable {
    /// Trades the one-time secret from a host's pairing link for a long-lived device token.
    case pair(secret: String, device: ClientDevice)
    case authenticate(token: String, deviceID: UUID)
    /// Whether this client is in the foreground and which task it shows.
    case activity(ClientActivity)
    /// Where the host sends this phone's task alerts. Sent after each authentication.
    case registerPush(PushRegistration)
    case subscribe(HostTopic)
    case unsubscribe(HostTopic)
    /// Fetches a custom project icon once; icons are referenced by key elsewhere.
    case icon(key: String)
    /// Fetches an image an agent showed in a task's transcript, by the path it
    /// wrote: absolute, `~/`, or relative to the task's directory. Images wider
    /// or taller than `maxPixelSize` come back scaled down to fit it.
    case image(taskID: String, path: String, maxPixelSize: Int)
    /// Fetches up to `length` bytes, from `offset`, of an audio or video file
    /// an agent showed in a task's transcript, by the path it wrote, so a
    /// client can stream and seek through it. `length` is capped at
    /// `HostProtocol.maxMediaRangeBytes`.
    case mediaRange(taskID: String, path: String, offset: Int64, length: Int)
    /// Fetches an image of a draft in a project's scratchpad by its key,
    /// scaled down to fit `maxPixelSize`.
    case scratchpadImage(key: String, maxPixelSize: Int)
    /// Adds folders on the host as one project, the first being its primary
    /// folder. A single folder that's already a project's primary folder
    /// finds that project. Only the host itself may.
    case addWorkspace(paths: [String])
    case workspace(id: UUID, action: WorkspaceAction)
    case command(workspaceID: UUID, commandID: UUID, action: CommandAction)
    /// The Mac checks linked checkout identity before removing a worktree.
    case deleteWorktree(workspaceID: UUID, repository: URL, target: URL)
    case localFile(workspaceID: UUID, request: FileRequest)
    /// Turns reaching the host through the relay on or off. Only the host itself may.
    case setRemoteAccess(Bool)
    /// Sets this host's advertised name; an empty name goes back to its computer name. Only the host itself may.
    case setHostName(String)
    /// Sets this host's advertised icon. Only the host itself may.
    case setHostIcon(HostIcon)
    /// Revokes a paired device and disconnects it. Only the host itself may.
    case forgetDevice(UUID)
}

nonisolated enum WorkspaceAction: Codable, Sendable {
    /// Puts a draft aside in the project's scratchpad, newest first, with its
    /// images as JPEG data.
    case addToScratchpad(text: String, images: [Data])
    case editScratchpadDraft(id: UUID, text: String)
    /// Removes a draft from the scratchpad. Replies `.queuedPrompt` with it as
    /// it was added, to put back in a composer.
    case removeScratchpadDraft(id: UUID)
    case setProjectType(String)
    case detectProjectType
    /// Copies an image file on the host as the project's icon. Only the host itself may.
    case setIcon(path: String)
    case clearIcon
    /// Moves the project to a position in the host's project order.
    case move(toIndex: Int)
    /// Removes the project from the host, leaving its folder alone. Only the host itself may.
    case remove
    case addCommand(title: String, script: String?)
    /// Runs a one-off script in `directory`, a folder of the project or of a
    /// linked worktree of it, in one of the project's terminals: a command
    /// with no script of its own that isn't running, or a new one. Replies
    /// `.command` with the terminal's ID.
    case runInTerminal(directory: String, script: String)
    /// One of the project's terminals to type into: one that isn't running,
    /// or a new one. Replies `.command` with its ID.
    case idleTerminal
    /// Replaces the project's folders, the first becoming its primary one.
    /// Only the host itself may.
    case setFolders([String])
}

nonisolated enum CommandAction: Codable, Sendable {
    /// Runs the command's saved script, or `script` once in its place, in
    /// `directory`: the project folder, or the same folder in a linked worktree
    /// of its repository that the client shows. A running command restarts.
    /// The saved script starts with cleared output; a one-off adds to it.
    case run(directory: String, script: String? = nil)
    /// Interrupts the running command, then terminates and kills it if it's
    /// asked again while it keeps running.
    case stop
    case clear
    case update(title: String, script: String?)
    /// Older companions request this. The host moves the script to the top in T3.
    case setDefault
    case move(toIndex: Int)
    case remove
}
