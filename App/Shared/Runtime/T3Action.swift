import Foundation

/// Input to this device’s T3 client.
nonisolated enum T3Action: Encodable, Sendable {
    case voiceOptions
    /// Nil checks availability before recording. Audio is mono 16 kHz signed 16-bit PCM.
    case dictation(destination: VoiceDestination, pcm: Data?)
    case stage(method: String, fields: [String: String])
    case htmlRender(attachmentID: String, title: String)
    case media(taskID: String, path: String)
    case projectIcon(workspaceID: UUID)
    case previewImage(workspaceID: UUID, path: String)
    case requireDeviceApproval
    case previewDraft(id: String, provider: AgentProvider?, workspaceID: UUID, settings: TaskStartSettings?, checkout: TaskStartCheckout)
    case loadEarlier(taskID: String)
    case loadSteps(taskID: String, foldID: String)
    case follow(taskID: String)
    case unfollow(taskID: String)
    case followGit(workspaceID: UUID, worktrees: [URL: URL])
    case unfollowGit(workspaceID: UUID, worktrees: [URL: URL])
    /// Fetches an image attached to a prompt in a task's transcript as it was
    /// sent, rather than the preview the transcript carries, by the prompt's
    /// message ID and the image's place among its images. Images wider or
    /// taller than `maxPixelSize` come back scaled down to fit it.
    case promptImage(taskID: String, messageID: String, index: Int, maxPixelSize: Int)
    case search(query: String, hostName: String)
    case moreSettled
    /// Reads a pull request on GitHub in full, or changes it there, by its
    /// URL. A change replies with it read again, which the badges of the
    /// tasks it's linked to take too.
    case pullRequest(url: URL, action: PullRequestAction)
    case task(id: String, action: TaskAction)
    /// Skills for a task, or for a new chat's provider and project before the task exists.
    case skills(taskID: String, provider: AgentProvider, workspaceID: UUID?, query: String)
    /// Creates a task in a project, in its folder as it is unless `checkout`
    /// asks for a worktree and the folder is a repository's main checkout.
    case compose(
        provider: AgentProvider?, workspaceID: UUID, settings: TaskStartSettings? = nil,
        checkout: TaskStartCheckout? = nil, initial: PendingPrompt
    )
    /// Sends a prompt to the task's agent, with any attached images as JPEG data.
    case prompt(taskID: String, text: String, images: [Data], queue: UUID? = nil)
    /// Stops the current turn and holds queued runs.
    case interrupt(taskID: String)
    #if os(macOS)
    enum ProjectEdit: Encodable, Sendable { case rename(String) }
    case workspace(id: UUID, action: ProjectEdit)
    #endif
    case git(workspaceID: UUID, repository: URL, operation: GitOperation)
    case files(workspaceID: UUID, request: FileRequest)
    case terminal(action: TerminalAction, workspaceID: UUID, commandID: UUID, runID: UUID, data: String? = nil)
}

nonisolated enum TaskAction: Codable, Sendable {
    case settle
    case restore
    case snooze(until: Date? = nil, preset: SnoozePreset? = nil)
    case unsnooze
    case markRead
    case markUnread
    case rename(title: String)
    /// A reply forks its exact T3 run. The thread menu uses the latest stable point.
    case fork(runID: String?)
    /// Starts a side chat about the conversation so far, replacing the task's
    /// previous one. The reply names it.
    case startSideChat
    case delete
    /// Switches the model, and its reasoning effort when it has one, for the
    /// agent's next turns. The model is one its provider lists.
    case selectModel(id: String, reasoningEffort: String?)
    /// Turns fast mode on or off for the agent's next turns.
    case setFastMode(Bool)
    /// Changes how freely the agent acts without asking. A mode the task lists
    /// as needing a restart restarts its session. The change waits for a
    /// running turn to end.
    case setPermissionMode(PermissionMode)
    /// Actions target a specific T3 run even if the queue has since moved.
    case sendQueued(runID: String)
    case editQueued(runID: String, text: String, images: [Data])
    case cancelQueued(runID: String)
    case respond(interactionID: String, decision: AgentDecision)
}

nonisolated enum PullRequestAction: Codable, Sendable {
    /// Replies `.pullRequest` with what its tab shows.
    case details
    case files
    case diff(GitDiffReference)
    case markReady
    case convertToDraft
    /// Merges it, then deletes its branch on GitHub with `deleteBranch`.
    case merge(PullRequestMergeMethod, deleteBranch: Bool)
    case close
    case reopen
}
