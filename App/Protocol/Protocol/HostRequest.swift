import Foundation

nonisolated enum HostRequest: Codable, Sendable {
    /// Trades the one-time secret from a host's pairing link for a long-lived device token.
    case pair(secret: String, device: ClientDevice)
    case authenticate(token: String, deviceID: UUID)
    /// One MCP JSON-RPC message for the host's tools, from an agent's
    /// gateway such as ChatGPT's. The host decides what the device may call.
    /// Replies `.mcp`, empty for a notification.
    case mcp(message: Data)
    /// Whether this client is in the foreground and which task it shows.
    case activity(ClientActivity)
    /// Where the host sends this phone's task alerts. Sent after each authentication.
    case registerPush(PushRegistration)
    case subscribe(HostTopic)
    case followTranscript(taskID: String, subscription: TranscriptSubscription)
    case earlierTranscript(taskID: String, subscription: UUID)
    case unsubscribe(HostTopic)
    /// Fetches a custom project icon once; icons are referenced by key elsewhere.
    case icon(key: String)
    /// Fetches a page an agent showed in a task's transcript, by its `TranscriptPage.key`.
    case page(taskID: String, key: String)
    /// Fetches an image an agent showed in a task's transcript, by the path it
    /// wrote: absolute, `~/`, or relative to the task's directory. Images wider
    /// or taller than `maxPixelSize` come back scaled down to fit it. Pages
    /// include their key to use that page's image folders, even for paths
    /// JavaScript assembles at runtime. Omitted by Markdown and older clients.
    case image(taskID: String, path: String, maxPixelSize: Int, pageKey: String? = nil)
    /// Fetches up to `length` bytes, from `offset`, of an original media file
    /// an agent showed in a task's transcript, by the path it wrote, so a
    /// client can stream and seek through it. `length` is capped at
    /// `HostProtocol.maxMediaRangeBytes`.
    case mediaRange(taskID: String, path: String, offset: Int64, length: Int)
    /// Fetches an image attached to a prompt in a task's transcript as it was
    /// sent, rather than the preview the transcript carries, by the prompt's
    /// message ID and the image's place among its images. Images wider or
    /// taller than `maxPixelSize` come back scaled down to fit it.
    case promptImage(taskID: String, messageID: String, index: Int, maxPixelSize: Int)
    /// Fetches an image of a draft in a project's scratchpad by its key,
    /// scaled down to fit `maxPixelSize`.
    case scratchpadImage(key: String, maxPixelSize: Int)
    case agentUsage(AgentProvider)
    /// The host's own settings install or remove its optional speech model.
    case setDictationEnabled(Bool)
    /// One finished mono AAC recording, sent only to the dictation host.
    case transcribe(audio: Data)
    case refreshTasks
    /// The client opened a linked pull request, so its task's PR badges need an update.
    case openedPullRequest(taskID: String)
    /// Reads a pull request on GitHub in full, or changes it there, by its
    /// URL. A change replies with it read again, which the badges of the
    /// tasks it's linked to take too.
    case pullRequest(url: URL, action: PullRequestAction)
    case task(id: String, action: TaskAction)
    /// Skills for a task, or for a new chat's provider and project before the task exists.
    case skills(taskID: String, provider: AgentProvider, workspaceID: UUID?)
    /// Creates a task in a project, in its folder as it is unless `checkout`
    /// asks for a worktree and the folder is a repository's main checkout.
    /// `worktreePrompt` previews the first prompt for naming only. The
    /// client still sends the prompt separately once the task exists.
    /// An agent's task is listed under whoever started it, its session or
    /// else its device, unless it's `standalone`: then it's listed on its
    /// own, as one the user started, and reports to no one.
    case compose(
        provider: AgentProvider, workspaceID: UUID, settings: TaskStartSettings? = nil,
        checkout: TaskStartCheckout? = nil, standalone: Bool? = nil, worktreePrompt: String? = nil
    )
    /// Sends a prompt to the task's agent, with any attached images as JPEG data.
    /// With `queue`, the prompt waits for the agent's current turn to end
    /// rather than joining it, added to any prompt already waiting; a prompt
    /// that starts waiting takes `queue` as its ID. An agent that isn't
    /// working gets it at once.
    case prompt(taskID: String, text: String, images: [Data], queue: UUID? = nil)
    /// Saves files to attach to a prompt, such as PDFs or archives, each
    /// under its own name. Replies `.promptFiles` with where, for the prompt
    /// to reference with `PromptReference`.
    case savePromptFiles([PromptFile])
    /// Stops the agent's current turn. The user's prompt queued behind it, if
    /// any, comes back as `.queuedPrompt` for the composer rather than
    /// starting the next turn, and an agent's is dropped, which that agent
    /// hears. An agent's stop drops only a prompt it queued.
    case interrupt(taskID: String)
    /// Adds folders on the host as one project, the first being its primary
    /// folder. A single folder that's already a project's primary folder
    /// finds that project. Only the host itself may.
    case addWorkspace(paths: [String])
    case workspace(id: UUID, action: WorkspaceAction)
    case command(workspaceID: UUID, commandID: UUID, action: CommandAction)
    case git(workspaceID: UUID, repository: URL, operation: GitOperation)
    case files(workspaceID: UUID, request: FileRequest)
    /// Turns reaching the host through the relay on or off. Only the host itself may.
    case setRemoteAccess(Bool)
    /// Sets this host's advertised name; an empty name goes back to its computer name. Only the host itself may.
    case setHostName(String)
    /// Sets this host's advertised icon. Only the host itself may.
    case setHostIcon(HostIcon)
    /// Revokes a paired device and disconnects it. Only the host itself may.
    case forgetDevice(UUID)
    /// A request this host doesn't know, from a newer client.
    case unsupported
}

nonisolated enum TaskAction: Codable, Sendable {
    case settle
    case restore
    case snooze(until: Date)
    case unsnooze
    /// Acknowledges the result, just like opening the task on the host.
    case viewed
    case markRead
    case markUnread
    case rename(title: String)
    /// Forks the chat into a new one with a provider: its own, which copies
    /// the conversation itself, or the other, which takes over the
    /// conversation shown so far. Given a prompt's `editTarget`, the fork has
    /// only the conversation before that prompt. The reply names the fork.
    case fork(into: AgentProvider, before: String? = nil)
    /// Starts a side chat about the conversation so far, replacing the task's
    /// previous one. The reply names it.
    case startSideChat
    case delete
    /// Opens the conversation in the host's default terminal app, attached to
    /// the same running session. Only the host itself may.
    case openTerminal
    /// Switches the model, and its reasoning effort when it has one, for the
    /// agent's next turns. The model is one its provider lists.
    case selectModel(id: String, reasoningEffort: String?)
    /// Turns fast mode on or off for the agent's next turns.
    case setFastMode(Bool)
    /// Changes how freely the agent acts without asking. A mode the task lists
    /// as needing a restart restarts its session. The change waits for a
    /// running turn to end.
    case setPermissionMode(PermissionMode)
    /// Removes this prompt and later conversation, keeping files unchanged.
    case rewind(messageID: String)
    /// Takes back the prompt waiting for the agent's turn to end, so it can be
    /// edited. Replies `.queuedPrompt`.
    case takeQueuedPrompt
    case respond(interactionID: String, decision: AgentDecision)
    /// Stops one of the task's background shells, which its agent hears
    /// about as a failed command. Only for shells listed as `canStop`.
    case stopBackgroundSession(id: String)
}

nonisolated enum PullRequestAction: Codable, Sendable {
    /// Replies `.pullRequest` with what its tab shows.
    case details
    case markReady
    case convertToDraft
    /// Merges it, then deletes its branch on GitHub with `deleteBranch`.
    case merge(PullRequestMergeMethod, deleteBranch: Bool)
    case close
    case reopen
}

/// How a pull request's commits go into the branch it merges into.
nonisolated enum PullRequestMergeMethod: String, Codable, Sendable, CaseIterable {
    case squash, merge, rebase
}

nonisolated enum WorkspaceAction: Codable, Sendable {
    /// Names the project; an empty name goes back to its folder's.
    case rename(String)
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
    /// Types a reply into the running command and presses Return.
    case input(String)
    case key(CommandKey)
    case clear
    case update(title: String, script: String?)
    case setDefault
    case move(toIndex: Int)
    case remove
}
