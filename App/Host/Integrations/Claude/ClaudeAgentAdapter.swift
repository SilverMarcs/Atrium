import Foundation
import OSLog

@MainActor
final class ClaudeAgentAdapter: AgentProviderAdapter {
    let provider = AgentProvider.claude
    let capabilities: AgentCapabilities = []
    private(set) var defaultSettings: TaskStartSettings?
    var onEvent: ((AgentEvent) -> Void)?
    private let history: ClaudeSessionHistory
    private let configDirectory: URL
    /// Claude's global config, where it caches account state such as whether fast mode is allowed.
    private let globalConfigFile: URL
    private var backgroundIDs: [String: String] = [:]
    private var backgroundSessions: [String: ClaudeBackgroundSession] = [:]
    var workerPIDs: [pid_t] {
        guard isEnabled else { return [] }
        return backgroundSessions.values.compactMap { $0.isRunning ? $0.pid : nil }
    }
    private var statusRevision = 0
    private var backgroundListTask: Task<[ClaudeBackgroundSession], Error>?
    private let daemon: ClaudeDaemonClient
    private let bridge: AgentBridgeServer
    private let instructions: AgentInstructions
    /// The settings and tool files written for the bridge endpoint they point at.
    private var launchSettings: (endpoint: AgentBridgeServer.Endpoint, files: LaunchFiles)?
    /// The session each of Diffs’ tool calls comes from, by tool use ID,
    /// as its PreToolUse hook reports just before Claude makes the call.
    private var toolCallSessions: [String: String] = [:]
    private var live: [String: ClaudeLiveTranscript] = [:]
    private var transcriptLoads: [String: Task<HistoryPage, Error>] = [:]
    /// Each folder's latest skill listing, running or recently finished.
    private var skillListings: [String: SkillListing] = [:]
    private static let skillListingLifetime = Duration.seconds(10)
    private var subscriptions: [String: UnixJSONConnection] = [:]
    private var subscriptionTasks: [String: Task<Void, Never>] = [:]
    private var decisions: [String: ClaudePendingDecision] = [:]
    private var isEnabled = true
    private var historyWatcher: FileSystemWatcher?
    private var outgoing: [String: [ClaudeOutgoingPrompt]] = [:]
    private var liveStatuses: [String: AgentThreadStatus] = [:]
    /// Sessions between a prompt and the end of its turn, by session ID.
    private var runningTurns: Set<String> = []
    /// What each session waits for in a dialog only its terminal shows, by session ID.
    private var terminalPrompts: [String: String] = [:]
    /// Terminal dialogs waiting out a moment before they're shown, by session ID.
    private var pendingTerminalPrompts: [String: (prompt: String, task: Task<Void, Never>)] = [:]
    private struct UnsavedTurn: Equatable {
        /// The latest Stop record saved when the turn ended, from an earlier stop.
        let previousStop: String?
    }
    /// Turns whose Stop hook ran before Claude saved them, keyed by session.
    /// Their chat stays as the hooks reported it until history has all of it.
    private var unsavedTurns: [String: UnsavedTurn] = [:]
    /// Settings sent to each thread as slash commands that its transcript doesn't show yet.
    private var settingsOverrides: [String: ClaudeSettingsOverride] = [:]
    /// Side chats by their session ID, while they last.
    private var sideChats: [String: ClaudeSideChat] = [:]
    /// Each model's context window as Claude reported it, and the models whose window was asked for.
    private var contextWindows: [String: Int] = [:]
    private var askedContextWindows: Set<String> = []
    /// Choices Claude has yet to confirm, separate from the mode in effect.
    private var pendingPermissionModes: [String: PermissionMode] = [:]
    private var permissionSwitches: [String: Task<Void, Error>] = [:]
    /// The modes Claude's settings on this Mac allow, as last checked.
    private var allowedPermissionModes = PermissionMode.allCases
    /// Chats without hooks that were sent a prompt mid-turn, connected once the turn ends.
    private var awaitingHooks: [String: AgentThread] = [:]
    private var hookConnections: [String: Task<Bool, Never>] = [:]
    /// Running background Bash/Monitor tasks across active Claude sessions.
    private var activeBackgroundShells: [AgentBackgroundSession] = []
    /// Shells stopped from Diffs, hidden until Claude records that they ended.
    private var stoppedShells: Set<String> = []
    private var backgroundShellLivenessTask: Task<Void, Never>?
    /// Counts refreshes, so only the latest one's findings are kept.
    private var backgroundShellRefreshes = 0

    init(bridge: AgentBridgeServer, instructions: AgentInstructions, configDirectory: URL? = nil) {
        self.bridge = bridge
        self.instructions = instructions
        let configured = IntegrationProcess.environment["CLAUDE_CONFIG_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        let directory = configDirectory ?? configured
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
        self.configDirectory = directory.standardizedFileURL.resolvingSymlinksInPath()
        daemon = ClaudeDaemonClient(configDirectory: self.configDirectory)
        history = ClaudeSessionHistory(configDirectory: self.configDirectory)
        // The global config sits beside the default config directory, or inside a custom one.
        globalConfigFile = (configDirectory ?? configured)?.appending(path: ".claude.json")
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude.json")
        bridge.onClaudeHook = { [weak self] body in
            guard let self, self.isEnabled else { return Data("{}".utf8) }
            return try await self.receiveHook(body)
        }
    }

    func listThreads() async throws -> [AgentThread] {
        try watchHistory()
        try await refreshBackgroundSessions()
        let saved = try await history.listThreads()
        var threads = Dictionary(saved.map { ($0.sessionID, $0) }, uniquingKeysWith: { _, new in new })
        // A job without saved history is shown only while it runs: an exited one is a draft
        // that never got a prompt or a thread whose history was deleted.
        for session in backgroundSessions.values where session.isRunning {
            guard let thread = session.thread, threads[thread.sessionID] == nil else { continue }
            threads[thread.sessionID] = thread
        }
        let sessions = AgentThread.unique(threads.values.map(withStatus))
        var subagents: [AgentThread] = []
        // Only recent sessions are shown, so only theirs are looked for.
        for session in sessions.prefix(Self.sessionsWithSubagents) {
            subagents += await history.subagents(of: session.sessionID).map { subagentThread($0, of: session) }
        }
        Task { await refreshBackgroundShells() }
        return sessions + subagents + sideChats.values.map(\.thread)
    }

    /// Recomputes running background Bash/Monitor sessions across all live Claude processes
    /// (both `claude --bg` jobs and interactive terminal sessions).
    private func refreshBackgroundShells() async {
        backgroundShellRefreshes += 1
        let refresh = backgroundShellRefreshes
        var live: [String: (startedAt: Date, cwd: String)] = await history.liveSessions()
        for (sessionID, job) in backgroundSessions where job.isRunning {
            let startedAt = Date(timeIntervalSince1970: job.startedAt / 1000)
            live[sessionID] = (startedAt, job.cwd)
        }
        var found: [AgentBackgroundSession] = []
        var listed: Set<String> = []
        for (sessionID, info) in live {
            let tasks = await history.backgroundTasks(of: sessionID)
            for task in tasks where task.startedAt >= info.startedAt.addingTimeInterval(-2) {
                let id = "claude:\(sessionID):\(task.taskID)"
                listed.insert(id)
                guard !stoppedShells.contains(id) else { continue }
                found.append(AgentBackgroundSession(
                    id: id,
                    provider: .claude,
                    sessionID: sessionID,
                    title: task.title,
                    command: task.command,
                    directory: task.directory.isEmpty ? info.cwd : task.directory,
                    startedAt: task.startedAt,
                    outputFilePath: task.outputFilePath,
                    itemID: task.toolUseID,
                    // Stopping finds the shell by its output file, which a Monitor has none of.
                    canStop: task.outputFilePath != nil
                ))
            }
        }
        guard refresh == backgroundShellRefreshes, isEnabled else { return }
        stoppedShells.formIntersection(listed)
        found.sort(by: AgentBackgroundSession.newestFirst)
        updateBackgroundShellLiveness(hasActive: !found.isEmpty)
        guard found != activeBackgroundShells else { return }
        activeBackgroundShells = found
        onEvent?(.backgroundSessionsChanged(found))
    }

    /// Claude can't stop one background shell from outside, so this ends the
    /// processes writing its output file, as its own TaskStop tool would: each
    /// shell leads its own process group. Claude hears the command failed, and
    /// the shell stays hidden until its transcript records that.
    func stopBackgroundSession(_ session: AgentBackgroundSession) async throws {
        guard let path = session.outputFilePath else {
            throw IntegrationError(message: "Claude can’t stop this background task on its own.")
        }
        // Only processes with their standard output on the file: the shell and what it runs.
        let data = try await IntegrationProcess.run(executable: URL(filePath: "/usr/sbin/lsof"), arguments: ["-t", "-a", "-d", "1", path], acceptedExitCodes: [0, 1])
        let writers = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
        let stopped = Set(writers).filter { getpgid($0) == $0 && kill(-$0, SIGTERM) == 0 }
        guard !stopped.isEmpty else {
            throw IntegrationError(message: "This shell has already ended, or Diffs couldn’t find it.")
        }
        stoppedShells.insert(session.id)
        await refreshBackgroundShells()
    }

    /// Re-checks live PIDs periodically while background shells are active so an interactive
    /// terminal Claude session that exits without writing a completion record clears promptly.
    private func updateBackgroundShellLiveness(hasActive: Bool) {
        guard isEnabled, hasActive else {
            backgroundShellLivenessTask?.cancel()
            backgroundShellLivenessTask = nil
            return
        }
        guard backgroundShellLivenessTask == nil else { return }
        backgroundShellLivenessTask = Task { [weak self] in
            // A cancelled loop's handle was already cleared, maybe replaced.
            defer { if !Task.isCancelled { self?.backgroundShellLivenessTask = nil } }
            while let self, !Task.isCancelled, self.isEnabled, !self.activeBackgroundShells.isEmpty {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, self.isEnabled else { return }
                await self.refreshBackgroundShells()
            }
        }
    }

    func readThread(_ id: String) async throws -> AgentThread? {
        if let sideChat = sideChats[id] { return sideChat.thread }
        if let (parentID, agentID) = Self.subagent(in: id) {
            guard let parent = try await readThread(parentID) else { return nil }
            return await history.subagent(of: parentID, agentID: agentID).map { subagentThread($0, of: parent) }
        }
        return try await (history.readThread(id) ?? backgroundSessions[id]?.thread).map(withStatus)
    }

    // MARK: - Side chats

    func startSideChat(of thread: AgentThread) async throws -> AgentThread {
        guard UUID(uuidString: thread.sessionID) != nil else { throw IntegrationError(message: "Invalid Claude session identifier.") }
        // Claude saves a session with its first prompt, and a side question reads what it saved.
        guard try await history.readThread(thread.sessionID) != nil else {
            throw IntegrationError(message: "Send Claude a message first, then start a side chat.")
        }
        let sideChat = ClaudeSideChat(about: thread)
        let id = sideChat.thread.sessionID
        sideChat.onChange = { [weak self, weak sideChat] in
            guard let self, let sideChat else { return }
            self.onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(status: sideChat.thread.status, updatedAt: sideChat.thread.updatedAt)))
            self.onEvent?(.transcriptChanged(sessionID: id))
        }
        sideChats[id] = sideChat
        return sideChat.thread
    }

    func endSideChat(_ thread: AgentThread) async {
        sideChats.removeValue(forKey: thread.sessionID)?.cancel()
    }

    /// The session's own system prompt and model, so a side question reuses
    /// the prompt Claude has cached for it.
    private func sideQuestionOptions(about sessionID: String, model: String?) -> [String] {
        let launch = backgroundIDs[sessionID].flatMap { try? daemon.launchOptions(jobID: $0) } ?? []
        func value(of option: String) -> String? {
            launch.firstIndex(of: option).flatMap { launch.indices.contains($0 + 1) ? launch[$0 + 1] : nil }
        }
        let prompt = value(of: "--append-system-prompt")
            ?? instructions.text(directory: backgroundSessions[sessionID]?.cwd ?? "")
        var options = ["--append-system-prompt", prompt]
        if let model = model ?? value(of: "--model") {
            options += ["--model", model]
        }
        return options
    }

    // MARK: - Subagents

    private static let sessionsWithSubagents = 40


    /// A subagent's session ID: its session's, then its agent ID.
    private static func subagentSessionID(_ parentID: String, agentID: String) -> String { "\(parentID):\(agentID)" }

    private static func subagent(in sessionID: String) -> (parentID: String, agentID: String)? {
        let parts = sessionID.split(separator: ":")
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    /// Claude marks a subagent finished when it reports back. Until then it
    /// runs, unless its turn was interrupted or the job that ran it stopped:
    /// subagents run in the background, so their session can be idle meanwhile.
    /// A job resuming the session doesn't revive one the last job left
    /// unfinished, so it runs only once it's written to since the job began.
    private func subagentThread(_ subagent: ClaudeSessionHistory.Subagent, of session: AgentThread) -> AgentThread {
        let isRunning = backgroundSessions[session.sessionID].map { job in
            job.isRunning && subagent.updatedAt >= Date(timeIntervalSince1970: job.startedAt / 1000)
        } == true && !subagent.wasInterrupted
        return AgentThread(
            sessionID: Self.subagentSessionID(session.sessionID, agentID: subagent.agentID), provider: .claude,
            title: subagent.title, directory: session.directory, updatedAt: subagent.updatedAt,
            status: subagent.isFinished ? .done : isRunning ? .processing : .stopped,
            isMainTask: false, hasProviderTitle: true, projectDirectory: session.projectDirectory,
            model: subagent.reply?.model, reasoningEffort: subagent.reply?.effort, isFastMode: subagent.reply?.isFastMode,
            parentSessionID: session.sessionID, edits: subagent.edits
        )
    }

    private func watchHistory() throws {
        guard historyWatcher == nil else { return }
        let projects = configDirectory.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        historyWatcher = FileSystemWatcher(url: projects, latency: 0.3, ignoredSubstrings: [], onPathsChanged: { @Sendable [weak self] paths in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                for path in paths {
                    let url = URL(fileURLWithPath: path)
                    // A subagent's files sit in a folder beside its session's transcript.
                    if url.deletingLastPathComponent().lastPathComponent == "subagents",
                       let agentID = ClaudeSessionHistory.subagentID(inFileNamed: url.lastPathComponent) {
                        let parentID = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                        guard UUID(uuidString: parentID) != nil else { continue }
                        let id = Self.subagentSessionID(parentID, agentID: agentID)
                        self.onEvent?(.threadInvalidated(sessionID: id))
                        self.onEvent?(.transcriptChanged(sessionID: id))
                        continue
                    }
                    let id = url.lastPathComponent == "custom-title.json"
                        ? url.deletingLastPathComponent().lastPathComponent : url.deletingPathExtension().lastPathComponent
                    guard UUID(uuidString: id) != nil else { continue }
                    self.onEvent?(.threadInvalidated(sessionID: id))
                    if self.unsavedTurns[id] != nil { await self.loadSavedTurn(id) }
                    if self.awaitingHooks[id] != nil { self.onEvent?(.transcriptChanged(sessionID: id)) }
                }
                await self.refreshBackgroundShells()
            }
        })
    }

    func historyPage(for thread: AgentThread, before: HistoryCursor?,
                     preview: ((HistoryPage) async -> Void)?) async throws -> HistoryPage {
        if thread.isSideChat { return HistoryPage(messages: try sideChat(thread).messages) }
        if let parent = thread.parentSessionID, let agentID = Self.subagent(in: thread.sessionID)?.agentID {
            return try await history.page(parent, agentID: agentID, before: before)?.page ?? HistoryPage(messages: [])
        }
        if before == nil, let live = live[thread.sessionID] {
            return HistoryPage(messages: live.messages, before: live.before)
        }
        return try await savedPage(thread.sessionID, before: before)
    }

    private func savedPage(_ id: String, before: HistoryCursor? = nil) async throws -> HistoryPage {
        if let read = try await history.page(id, before: before) { return read.page }
        guard backgroundSessions[id] != nil else {
            throw IntegrationError(message: "Claude's history for this chat could not be found.")
        }
        return HistoryPage(messages: [])
    }

    /// Claude saves a turn's records in batches, so its last ones can reach the file after the Stop hook.
    /// The Stop record it saves once the hooks finish marks the whole turn as saved.
    private func loadSavedTurn(_ sessionID: String) async {
        guard let turn = unsavedTurns[sessionID],
              let saved = try? await history.page(sessionID),
              let stop = saved.stop, stop != turn.previousStop, !saved.page.messages.isEmpty,
              unsavedTurns[sessionID] == turn else { return }
        unsavedTurns[sessionID] = nil
        live[sessionID] = ClaudeLiveTranscript(history: saved.page)
        onEvent?(.transcriptChanged(sessionID: sessionID))
    }

    func openConversation(_ thread: AgentThread) async throws {
        _ = try await connect(to: thread, resumeIfNeeded: false)
    }

    /// Reading history or stopping a turn may attach to a running job, but must
    /// never restart one. Check the worker even if the chat still looks active.
    private func connect(to thread: AgentThread, resumeIfNeeded: Bool) async throws -> String? {
        // A subagent is read from its file and a side chat lives here, so neither has a conversation to open.
        guard !thread.isSubagent else { return nil }
        guard !thread.isSideChat else { _ = try sideChat(thread); return nil }
        guard UUID(uuidString: thread.sessionID) != nil else { throw IntegrationError(message: "Invalid Claude session identifier.") }
        _ = try await bridge.start()
        let sessions = try await listBackgroundSessions()
        let session: ClaudeBackgroundSession
        if let existing = sessions.first(where: { $0.kind == "background" && $0.sessionID == thread.sessionID && $0.isRunning }) {
            session = existing
        } else {
            guard resumeIfNeeded else { return nil }
            session = try await startBackgroundSession(directory: thread.directory, instructions: instructions.text(directory: thread.directory), resuming: thread.sessionID)
        }
        guard let id = session.id else { throw IntegrationError(message: "Claude did not provide a background identifier.") }
        backgroundIDs[thread.sessionID] = id
        backgroundSessions[thread.sessionID] = session
        reconcileTerminalPrompt(session)
        if try await hasHooks(jobID: id) {
            liveStatuses[thread.sessionID] = session.shownStatus
            _ = try await liveTranscript(thread.sessionID)
        }
        subscribe(sessionID: thread.sessionID, jobID: id)
        return id
    }

    func sendPrompt(_ text: String, images: [URL], to thread: AgentThread) async throws {
        if let sessionID = thread.sideChatParentSessionID {
            guard images.isEmpty else { throw IntegrationError(message: "Claude’s side questions take text only.") }
            let sideChat = try sideChat(thread)
            return try sideChat.ask(text, options: sideQuestionOptions(about: sessionID, model: sideChat.thread.model))
        }
        // Don't reconnect while a permission switch is restarting the worker.
        if let switching = permissionSwitches[thread.sessionID] { try await switching.value }
        guard let id = try await connect(to: thread, resumeIfNeeded: true) else { throw IntegrationError(message: "Claude is not connected.") }
        // A follow-up can arrive before the delayed Stop hook switches modes.
        if pendingPermissionModes[thread.sessionID] != nil, !isTurnRunning(thread.sessionID) {
            try await switchPermissionMode(of: thread.sessionID)
            guard pendingPermissionModes[thread.sessionID] == nil else {
                throw IntegrationError(message: "Claude is still switching permissions. Try sending again.")
            }
        }
        // A chat without hooks still takes the prompt; its turn shows from history once saved.
        // One without Diffs’ tools gets them too, once it isn't busy.
        let missing = try await missingLaunchOptions(jobID: id)
        var hasHooks = !missing.contains("--settings")
        if !missing.isEmpty, await connectHooks(to: thread, jobID: id) { hasHooks = true }
        let references = images.map { PromptAttachments.reference(to: $0) }
        // Claude recognizes a skill only when its slash command begins the prompt.
        let prompt = (text.first == "/" ? [text] + references : references + (text.isEmpty ? [] : [text]))
            .joined(separator: "\n")
        let outgoingPrompt = ClaudeOutgoingPrompt(wireText: prompt, displayText: text, images: images)
        if hasHooks { outgoing[thread.sessionID, default: []].append(outgoingPrompt) }
        // Never retry an acknowledged write: a failed acknowledgement can still mean
        // Claude queued the prompt. Let the user decide whether to resend.
        do { try await daemon.reply(prompt, jobID: id) }
        catch {
            outgoing[thread.sessionID]?.removeAll { $0.id == outgoingPrompt.id }
            throw error
        }
        // A prompt sent mid-turn joins the turn once its running tools finish, without stopping them.
        if !hasHooks { awaitingHooks[thread.sessionID] = thread }
        onEvent?(.threadUpdated(sessionID: thread.sessionID, update: AgentThreadUpdate(status: .processing, updatedAt: .now)))
    }

    /// Listing skills starts Claude, so requests for a folder share the one
    /// running and reuse its result for a few seconds. A failed one isn't kept.
    func skills(in directory: String) async throws -> [AgentSkill] {
        let now = ContinuousClock.now
        skillListings = skillListings.filter { $0.value.listedAt.map { now - $0 < Self.skillListingLifetime } ?? true }
        if let listing = skillListings[directory] { return try await listing.task.value }
        let task = Task { try await ClaudeSkills.list(directory: directory) }
        skillListings[directory] = SkillListing(task: task)
        do {
            let skills = try await task.value
            if skillListings[directory]?.task == task { skillListings[directory]?.listedAt = .now }
            return skills
        } catch {
            if skillListings[directory]?.task == task { skillListings[directory] = nil }
            throw error
        }
    }

    private struct SkillListing {
        let task: Task<[AgentSkill], Error>
        /// When it finished, or nil while it runs.
        var listedAt: ContinuousClock.Instant?
    }

    /// A prompt's message ID is also its `editTarget`. Rewinding and forking
    /// check the prompt is still saved, so this doesn't.
    func promptImages(of thread: AgentThread, messageID: String, only index: Int?) async throws -> [Data] {
        if let files = live[thread.sessionID]?.files[messageID], !files.isEmpty {
            if let index { return files.indices.contains(index) ? [try Data(contentsOf: files[index])] : [] }
            return try files.map { try Data(contentsOf: $0) }
        }
        if let parent = thread.parentSessionID, let agentID = Self.subagent(in: thread.sessionID)?.agentID {
            return try await history.promptImages(parent, messageID: messageID, agentID: agentID, only: index)
        }
        return try await history.promptImages(thread.sessionID, messageID: messageID, only: index)
    }

    func rewind(_ thread: AgentThread, before messageID: String) async throws -> [TranscriptMessage] {
        let messages = try await savedPrompts(of: thread, including: messageID)
        let sessions = try await listBackgroundSessions()
        guard !sessions.contains(where: {
            $0.sessionID == thread.sessionID && $0.isRunning && ($0.threadStatus == .processing || $0.threadStatus == .waiting)
        }) else {
            throw IntegrationError(message: "Wait for Claude to finish or stop it before editing a message.")
        }
        // The daemon's interactive workers do not accept SDK control requests.
        // Release this session's writer, let the CLI persist its own rewind,
        // and let the normal next send resume the same background job.
        try await stopThread(thread)
        try await rewindSavedSession(thread.sessionID, before: messageID,
                                     lastSeen: messages.last(where: { $0.role == .user })?.id ?? messageID, directory: thread.directory)
        let retained = try await savedPage(thread.sessionID)
        live[thread.sessionID] = ClaudeLiveTranscript(history: retained)
        onEvent?(.transcriptChanged(sessionID: thread.sessionID))
        onEvent?(.threadInvalidated(sessionID: thread.sessionID))
        return retained.messages
    }

    /// A background job forks only at the end and leaves its fork unsaved until
    /// its first prompt, so forks are made in print mode, which saves a fork
    /// once it takes a prompt. A local command saves it without asking the
    /// model, and rewinding the fork, to the prompt or else to the command,
    /// removes the command with whatever followed the prompt.
    func forkThread(_ thread: AgentThread, before messageID: String?) async throws -> AgentThread {
        guard UUID(uuidString: thread.sessionID) != nil else { throw IntegrationError(message: "Invalid Claude session identifier.") }
        if let messageID { _ = try await savedPrompts(of: thread, including: messageID) }
        let commandID = UUID().uuidString.lowercased()
        let output = try await runPrintMode(thread.sessionID, forking: true, requests: [[
            "type": "user", "uuid": commandID, "session_id": "", "parent_tool_use_id": NSNull(),
            "message": ["role": "user", "content": "/context"]
        ]], directory: thread.directory)
        guard let forkID = output.lazy.compactMap({ $0["session_id"] as? String }).first(where: { $0 != thread.sessionID }),
              UUID(uuidString: forkID) != nil else {
            throw IntegrationError(message: "Claude did not provide a forked session identifier.")
        }
        do {
            try await rewindSavedSession(forkID, before: messageID ?? commandID, lastSeen: commandID, directory: thread.directory)
            try await history.renameThread(forkID, to: thread.forkTitle, directory: thread.directory)
            let session = try await startBackgroundSession(directory: thread.directory, instructions: instructions.text(directory: thread.directory),
                                                           resuming: forkID, name: thread.forkTitle)
            guard let fork = session.thread else { throw IntegrationError(message: "Claude did not provide a forked session identifier.") }
            return fork
        } catch {
            try? await history.deleteThread(forkID, directory: thread.directory)
            throw error
        }
    }

    /// The saved conversation, which has to hold `messageID` as a prompt Claude can rewind to.
    private func savedPrompts(of thread: AgentThread, including messageID: String) async throws -> [TranscriptMessage] {
        guard UUID(uuidString: messageID) != nil,
              let messages = try await history.transcript(thread.sessionID),
              messages.contains(where: { $0.editTarget == messageID }) else {
            throw IntegrationError(message: "That message is no longer in the conversation. Reload it and try again.")
        }
        return messages
    }

    /// Rewinds a saved session no job is running to before a prompt, as Claude
    /// saves it. `lastSeen` is the newest prompt the session holds, which Claude
    /// checks so it doesn't remove a turn the caller hasn't seen.
    private func rewindSavedSession(_ sessionID: String, before messageID: String, lastSeen: String, directory: String) async throws {
        let output = try await runPrintMode(sessionID, requests: [["type": "control_request", "request_id": "rewind", "request": [
            "subtype": "rewind_conversation", "target_message_uuid": messageID, "last_seen_user_message_uuid": lastSeen
        ]]], directory: directory)
        let response = output.compactMap { $0["response"] as? [String: Any] }.first { $0["request_id"] as? String == "rewind" }
        let result = response?["response"] as? [String: Any]
        guard result?["rewound"] as? Bool == true else {
            throw IntegrationError(message: response?["error"] as? String ?? result?["reason"] as? String ?? "Claude could not rewind this message.")
        }
    }

    /// Resumes a saved session in print mode for SDK messages and control
    /// requests, after initializing, and returns what Claude printed.
    private func runPrintMode(_ sessionID: String, forking: Bool = false, requests: [[String: Any]], directory: String) async throws -> [[String: Any]] {
        var input = Data()
        for request in [["type": "control_request", "request_id": "initialize", "request": ["subtype": "initialize"]]] + requests {
            input.append(try JSONSerialization.data(withJSONObject: request))
            input.append(10)
        }
        let arguments = ["-p", "--resume", sessionID] + (forking ? ["--fork-session"] : [])
            + ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        let output = try await IntegrationProcess.run("claude", arguments: arguments, directory: directory, input: input, timeout: .seconds(60))
        return output.split(separator: 10).compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
    }

    func interrupt(_ thread: AgentThread) async throws {
        if thread.isSideChat { return try sideChat(thread).cancel() }
        // Escape only dismisses the front dialog. A waiting job can have several
        // subagents asking at once, and any one of them can wake its parent.
        if thread.status == .waiting || needsInput(thread.sessionID) {
            try await stopJob(of: thread.sessionID)
            onEvent?(.threadUpdated(sessionID: thread.sessionID, update: AgentThreadUpdate(status: .stopped)))
            return
        }
        guard let id = try await connect(to: thread, resumeIfNeeded: false) else { return }
        try await daemon.interrupt(jobID: id)
        // No hook tells of an interruption.
        if liveStatuses[thread.sessionID]?.isWorking == true {
            liveStatuses[thread.sessionID] = .stopped
        }
        if runningTurns.contains(thread.sessionID), let transcript = live[thread.sessionID] {
            transcript.add(.stopped)
            onEvent?(.transcriptChanged(sessionID: thread.sessionID))
        }
        endTurn(sessionID: thread.sessionID)
        onEvent?(.threadUpdated(sessionID: thread.sessionID, update: AgentThreadUpdate(status: .stopped)))
    }

    /// Background commands and agents outlive an interrupted turn, and an agent
    /// that finishes starts the next one, so the whole job stops: the
    /// session's own, or for a subagent the job of the session running it.
    /// The next prompt resumes it.
    func endBackgroundWork(_ thread: AgentThread) async throws {
        guard !thread.isSideChat else { return }
        try await stopJob(of: thread.parentSessionID ?? thread.sessionID)
    }

    func changeSettings(_ change: AgentSettingsChange, of thread: AgentThread) async throws {
        guard let id = try await connect(to: thread, resumeIfNeeded: true) else { return }
        if case .permissionMode(let mode) = change {
            let current = ClaudePermissions.launchedMode(try daemon.launchOptions(jobID: id))
            pendingPermissionModes[thread.sessionID] = current == mode && permissionSwitches[thread.sessionID] == nil ? nil : mode
            onEvent?(.threadInvalidated(sessionID: thread.sessionID))
            return try await switchPermissionMode(of: thread.sessionID)
        }
        for command in slashCommands(for: change, of: thread) { try await daemon.reply(command, jobID: id) }
        onEvent?(.threadInvalidated(sessionID: thread.sessionID))
    }

    /// Lists models the way the SDK does: Claude answers an `initialize` request
    /// with its picker's rows, without starting a conversation. Switching that
    /// session to bypassing permissions and to auto mode, which Claude refuses
    /// when its settings turn them off, tells which modes chats can use.
    func models() async throws -> [AgentModel] {
        let requests = [
            #"{"type":"control_request","request_id":"diffs","request":{"subtype":"initialize"}}"#,
            #"{"type":"control_request","request_id":"fullAccess","request":{"subtype":"set_permission_mode","mode":"bypassPermissions"}}"#,
            #"{"type":"control_request","request_id":"auto","request":{"subtype":"set_permission_mode","mode":"auto"}}"#
        ]
        let output = try await IntegrationProcess.run("claude", arguments: [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
            ClaudePermissions.allowBypassFlag
        ], input: Data(requests.map { $0 + "\n" }.joined().utf8), timeout: .seconds(30))
        let lines = output.split(separator: UInt8(ascii: "\n"))
        let response = lines.lazy
            .compactMap { try? JSONDecoder().decode(ClaudeInitializeResponse.self, from: Data($0)) }
            .first { $0.type == "control_response" && $0.requestID == "diffs" }
        let refused = Set(lines.compactMap { line -> String? in
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let reply = event["response"] as? [String: Any], reply["subtype"] as? String == "error" else { return nil }
            return reply["request_id"] as? String
        })
        allowedPermissionModes = PermissionMode.allCases.filter { !refused.contains($0.rawValue) }
        guard let options = response?.models else {
            throw IntegrationError(message: "Claude did not list its models.")
        }
        let file = globalConfigFile
        let allowsFastMode = await Task.detached { Self.organizationAllowsFastMode(configFile: file) }.value
        let environment = IntegrationProcess.environment
        let configDirectory = self.configDirectory
        let configured = await Task.detached { () -> TaskStartSettings in
            let data = try? Data(contentsOf: configDirectory.appending(path: "settings.json"))
            let settings = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let model = environment["ANTHROPIC_MODEL"] ?? settings["model"] as? String ?? environment["ANTHROPIC_DEFAULT_MODEL"]
            // Claude remembers the effort last chosen for each model under its full ID,
            // which outranks the older top-level effort.
            let resolvedModel = options.first { $0.value == (model ?? "default") }?.resolvedModel ?? model
            let modelSettings = settings["modelSettings"] as? [String: [String: Any]]
            let modelEffort = resolvedModel.flatMap { modelSettings?[$0]?["effortLevel"] as? String }
            return TaskStartSettings(
                model: model,
                reasoningEffort: environment["CLAUDE_CODE_EFFORT_LEVEL"] ?? modelEffort ?? settings["effortLevel"] as? String,
                isFastMode: settings["fastMode"] as? Bool
            )
        }.value
        let fallback = options.first { $0.value == "default" }?.resolvedModel
        defaultSettings = TaskStartSettings(
            model: configured.model == "default" ? fallback : configured.model ?? fallback,
            reasoningEffort: configured.reasoningEffort,
            isFastMode: allowsFastMode && configured.isFastMode == true
        )
        // "default" stands for one of the other rows, which tasks report running instead.
        return options.filter { $0.value != "default" }.map {
            $0.model(allowingFastMode: allowsFastMode, permissionModes: allowedPermissionModes)
        }
    }

    /// As Claude counts it for a session in the thread's folder with its model,
    /// which the SDK's context usage request reports without starting one.
    /// Each model's is asked once.
    func contextWindow(for thread: AgentThread) async -> Int? {
        if let window = thread.model.flatMap({ contextWindows[$0] }) { return window }
        let requests = [
            #"{"type":"control_request","request_id":"initialize","request":{"subtype":"initialize"}}"#,
            #"{"type":"control_request","request_id":"context","request":{"subtype":"get_context_usage"}}"#
        ]
        let model = thread.model.map { ["--model", $0] } ?? []
        guard let output = try? await IntegrationProcess.run("claude", arguments: [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence"
        ] + model, directory: thread.directory, input: Data(requests.map { $0 + "\n" }.joined().utf8), timeout: .seconds(30)) else { return nil }
        let window = output.split(separator: UInt8(ascii: "\n")).lazy.compactMap { line -> Int? in
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let response = event["response"] as? [String: Any], response["request_id"] as? String == "context" else { return nil }
            return (response["response"] as? [String: Any])?["maxTokens"] as? Int
        }.first
        if let model = thread.model, let window { contextWindows[model] = window }
        return window
    }

    /// Whether the account's organization allows fast mode, as Claude last checked.
    nonisolated private static func organizationAllowsFastMode(configFile: URL) -> Bool {
        guard let data = try? Data(contentsOf: configFile),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return config["penguinModeOrgEnabled"] as? Bool == true
    }

    /// The slash commands that make a change when Claude reads them as a prompt.
    /// The change shows from then on, until Claude's transcript reports it.
    private func slashCommands(for change: AgentSettingsChange, of thread: AgentThread) -> [String] {
        var override = settingsOverrides[thread.sessionID] ?? ClaudeSettingsOverride(reportedBy: thread)
        override.append(change)
        settingsOverrides[thread.sessionID] = override
        switch change {
        case .model(let model, let reasoningEffort):
            // The model goes first, as switching models restores that model's own effort.
            return ["/model \(model)"] + (reasoningEffort.map { ["/effort \($0)"] } ?? [])
        case .fastMode(let isOn):
            return ["/fast \(isOn ? "on" : "off")"]
        case .permissionMode:
            return []
        }
    }

    func renameThread(_ thread: AgentThread, to title: String, automatic: Bool) async throws {
        try await history.renameThread(thread.sessionID, to: title, directory: thread.directory, automatic: automatic)
        onEvent?(.threadInvalidated(sessionID: thread.sessionID))
    }

    func deleteThread(_ thread: AgentThread) async throws {
        try await stopThread(thread)
        // `claude agents --all` keeps listing stopped jobs, which would bring the thread back.
        for session in try await Self.backgroundSessions(daemon: daemon) where session.kind == "background" && session.sessionID == thread.sessionID {
            guard let id = session.id else { continue }
            _ = try await IntegrationProcess.run("claude", arguments: ["rm", id])
        }
        try await history.deleteThread(thread.sessionID, directory: thread.directory)
        backgroundIDs[thread.sessionID] = nil
        backgroundSessions[thread.sessionID] = nil
        settingsOverrides[thread.sessionID] = nil
        pendingPermissionModes[thread.sessionID] = nil
        onEvent?(.threadDeleted(sessionID: thread.sessionID))
    }

    func generateText(_ request: AgentTextRequest, model: String) async throws -> String {
        let schema = try JSONSerialization.data(withJSONObject: request.schema)
        let output = try await IntegrationProcess.run("claude", arguments: [
            "-p", "--safe-mode", "--no-session-persistence", "--model", model,
            "--tools", "", "--disable-slash-commands", "--permission-mode", "dontAsk",
            "--output-format", "json", "--json-schema", String(decoding: schema, as: UTF8.self)
        ], input: Data(request.prompt.utf8), timeout: .seconds(10))
        guard let reply = try JSONSerialization.jsonObject(with: output) as? [String: Any],
              reply["is_error"] as? Bool != true else { throw IntegrationError(message: "Claude couldn’t generate text.") }
        if let object = reply["structured_output"] as? [String: Any] {
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        return reply["result"] as? String ?? ""
    }

    func createThread(directory: String, settings: TaskStartSettings?, title: String?, worktree request: AgentWorktree?) async throws -> AgentThread {
        // Claude saves the name as the thread's title once it's saved, and lists it as the job's name until then.
        let session = try await startBackgroundSession(directory: directory, instructions: instructions.text(directory: directory), name: title,
                                                       settings: settings, worktree: request)
        guard var thread = session.thread else {
            throw IntegrationError(message: "Claude did not provide a session identifier.")
        }
        thread.title = title ?? "New Claude thread"
        thread.hasProviderTitle = title != nil
        thread.status = .idle
        // Its transcript names the model only with the first reply, so until then it shows the
        // one chosen, or else the default Claude starts it with, as the new chat did.
        let reasoningEffort = settings?.reasoningEffort ?? (settings?.model == nil ? defaultSettings?.reasoningEffort : nil)
        if let model = settings?.model ?? defaultSettings?.model {
            let change = AgentSettingsChange.model(model, reasoningEffort: reasoningEffort)
            var override = ClaudeSettingsOverride(reportedBy: thread)
            override.append(change)
            settingsOverrides[thread.sessionID] = override
            thread = change.applying(to: thread)
        }
        thread.permissionMode = settings?.permissionMode
        return thread
    }

    func prepareLaunch(for thread: AgentThread) async throws -> AgentLaunch {
        guard UUID(uuidString: thread.sessionID) != nil else {
            throw IntegrationError(message: "Invalid Claude session identifier.")
        }
        guard let id = try await connect(to: thread, resumeIfNeeded: true) else { throw IntegrationError(message: "Claude is not connected.") }
        return AgentLaunch(executable: "claude", arguments: ["attach", id])
    }

    func stopThread(_ thread: AgentThread) async throws {
        try await stopJob(of: thread.sessionID)
    }

    private func stopJob(of sessionID: String) async throws {
        awaitingHooks[sessionID] = nil
        pendingPermissionModes[sessionID] = nil
        let sessions = try await listBackgroundSessions()
        if let session = sessions.first(where: { $0.kind == "background" && $0.sessionID == sessionID }),
           let id = session.id, let pid = session.pid {
            // Keep outstanding decisions alive until the worker has actually stopped.
            _ = try await IntegrationProcess.run("claude", arguments: ["stop", id])
            try await AgentProcessExit.wait(for: pid)
        }
        closeSubscription(sessionID)
        endTurn(sessionID: sessionID)
        live[sessionID] = nil
        unsavedTurns[sessionID] = nil
        outgoing[sessionID] = nil
        liveStatuses[sessionID] = nil
        try await refreshBackgroundSessions()
    }

    func setEnabled(_ isEnabled: Bool) {
        self.isEnabled = isEnabled
        if !isEnabled {
            historyWatcher?.stop()
            historyWatcher = nil
            for id in Array(subscriptions.keys) { closeSubscription(id) }
            for id in Array(subscriptionTasks.keys) { closeSubscription(id) }
            for id in Set(decisions.values.map(\.sessionID)) { resolveDecisions(sessionID: id) }
            live.removeAll()
            unsavedTurns.removeAll()
            outgoing.removeAll()
            liveStatuses.removeAll()
            runningTurns.removeAll()
            terminalPrompts.removeAll()
            for pending in pendingTerminalPrompts.values { pending.task.cancel() }
            pendingTerminalPrompts.removeAll()
            backgroundListTask?.cancel()
            statusRevision += 1
            for sideChat in sideChats.values { sideChat.cancel() }
            sideChats.removeAll()
            backgroundShellLivenessTask?.cancel()
            backgroundShellLivenessTask = nil
            if !activeBackgroundShells.isEmpty {
                activeBackgroundShells = []
                onEvent?(.backgroundSessionsChanged([]))
            }
        }
    }

    private func sideChat(_ thread: AgentThread) throws -> ClaudeSideChat {
        guard let sideChat = sideChats[thread.sessionID] else { throw IntegrationError(message: "This side chat has ended. Start a new one.") }
        return sideChat
    }

    /// Starts a background job with the chat's instructions, which a job that
    /// already ran the session keeps from its own launch.
    /// Claude creates the named checkout under `.claude/worktrees/`.
    private func startBackgroundSession(directory: String, instructions: String, resuming sessionID: String? = nil, name: String? = nil, settings startSettings: TaskStartSettings? = nil, worktree: AgentWorktree? = nil) async throws -> ClaudeBackgroundSession {
        try watchHistory()
        // Claude refuses an --add-dir folder it hasn't trusted, so trust the project's other folders too.
        let otherFolders = self.instructions.otherFolders(for: directory)
        for folder in [directory] + otherFolders {
            try await ClaudeWorkspaceTrust.accept(directory: folder, configFile: globalConfigFile)
        }
        try ClaudePermissionPrompts.accept(configDirectory: configDirectory)
        let files = try await settingsForBridge()
        let existingBackground: Bool
        if let sessionID {
            existingBackground = try await listBackgroundSessions().contains { $0.kind == "background" && $0.sessionID == sessionID }
        } else { existingBackground = false }
        // Any new options on a saved background job tell Claude to COPY it,
        // even if those options equal its old ones. Preserve the job's options.
        var arguments = ["--bg"]
        if !existingBackground {
            arguments += files.arguments + ["--append-system-prompt", instructions, ClaudePermissions.allowBypassFlag]
            // The project's other folders, which its tools may reach too.
            for folder in otherFolders { arguments += ["--add-dir", folder] }
        }
        if let mode = startSettings?.permissionMode { arguments += ["--permission-mode", ClaudePermissions.value(for: mode)] }
        if let model = startSettings?.model { arguments += ["--model", model] }
        if let effort = startSettings?.reasoningEffort { arguments += ["--effort", effort] }
        if let sessionID { arguments += ["--resume", sessionID] }
        if let worktree {
            let repository = URL(filePath: directory, directoryHint: .isDirectory)
            let folder = try await worktree.availableName(
                in: repository, under: repository.appending(path: ".claude/worktrees"), branchPrefix: "worktree-"
            )
            try Task.checkCancellation()
            arguments += ["--worktree", folder]
        }
        if let name { arguments += ["--name", name] }
        let output = try await IntegrationProcess.run("claude", arguments: arguments, directory: directory, timeout: .seconds(120))
        guard let line = String(decoding: output, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix("backgrounded") }),
              let field = line.split(separator: "·").dropFirst().first,
              let identifier = field.split(whereSeparator: \.isWhitespace).first else {
            throw IntegrationError(message: "Claude did not return a background session identifier.")
        }
        let id = String(identifier)
        do {
            let session = try await runningSession(jobID: id)
            guard let thread = session.thread else {
                throw IntegrationError(message: "Claude did not provide its background conversation identifier.")
            }
            guard sessionID == nil || thread.sessionID == sessionID else {
                throw IntegrationError(message: "This Claude conversation is already open elsewhere. Close that session before opening it here.")
            }
            backgroundIDs[thread.sessionID] = id
            backgroundSessions[thread.sessionID] = session
            return session
        } catch {
            _ = try? await Task {
                try await IntegrationProcess.run("claude", arguments: ["stop", id], directory: directory)
            }.value
            throw error
        }
    }

    /// Waits for a job `claude --bg` just started to be running with a session,
    /// checking again whenever Claude writes the job's state or its worker roster.
    private func runningSession(jobID: String) async throws -> ClaudeBackgroundSession {
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let job = "/jobs/\(jobID)/"
        let watcher = FileSystemWatcher(urls: [configDirectory.appending(path: "jobs"), configDirectory.appending(path: "daemon")],
                                        latency: 0.1, ignoredSubstrings: []) { @Sendable paths in
            if paths.contains(where: { $0.contains(job) || $0.hasSuffix("/roster.json") }) { continuation.yield() }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(30))
            continuation.finish()
        }
        defer {
            watcher.stop()
            deadline.cancel()
            continuation.finish()
        }
        // The job may already be running before the first change arrives.
        continuation.yield()
        for await _ in changes {
            // A fresh listing, as one already in flight may predate the change.
            if let session = try await Self.backgroundSessions(daemon: daemon).first(where: {
                $0.kind == "background" && $0.id == jobID && $0.pid != nil && $0.status != nil
                    && $0.state != "stopped" && $0.state != "failed"
            }) { return session }
        }
        try Task.checkCancellation()
        throw IntegrationError(message: "Claude did not provide its background conversation identifier.")
    }

    nonisolated private static func backgroundSessions(daemon: ClaudeDaemonClient) async throws -> [ClaudeBackgroundSession] {
        let data = try await IntegrationProcess.run("claude", arguments: ["agents", "--json", "--all"])
        return try JSONDecoder().decode([ClaudeBackgroundSession].self, from: data).map { session in
            var session = session
            session.readJobState(from: daemon)
            return session
        }
    }

    private func listBackgroundSessions() async throws -> [ClaudeBackgroundSession] {
        if let backgroundListTask { return try await backgroundListTask.value }
        let task = Task { [daemon] in try await Self.backgroundSessions(daemon: daemon) }
        backgroundListTask = task
        defer { backgroundListTask = nil }
        return try await task.value
    }

    private func refreshBackgroundSessions() async throws {
        statusRevision += 1
        let revision = statusRevision
        let expectedIDs = backgroundIDs
        let sessions = try await listBackgroundSessions()
        try Task.checkCancellation()
        guard revision == statusRevision else { return }
        let presentIDs = Set(sessions.filter { $0.kind == "background" }.compactMap(\.sessionID))
        for (sessionID, id) in expectedIDs where backgroundIDs[sessionID] == id && !presentIDs.contains(sessionID) {
            backgroundSessions[sessionID] = nil
            backgroundIDs[sessionID] = nil
            setTerminalPrompt(nil, sessionID: sessionID)
            onEvent?(.threadUpdated(sessionID: sessionID, update: AgentThreadUpdate(status: .unknown)))
        }
        for session in sessions where session.kind == "background" {
            guard let sessionID = session.sessionID, let id = session.id else { continue }
            backgroundIDs[sessionID] = id
            let previous = backgroundSessions.updateValue(session, forKey: sessionID)
            reconcileTerminalPrompt(session)
            // Only a turn seen ending, as a listing can predate the turn a prompt just started.
            let turnEnded = previous?.threadStatus.isWorking == true && !session.threadStatus.isWorking
            if turnEnded, let thread = awaitingHooks.removeValue(forKey: sessionID), session.isRunning {
                Task { _ = await connectHooks(to: thread, jobID: id) }
            }
            if turnEnded, session.isRunning { switchPermissionModeLater(of: sessionID) }
            guard previous != session else { continue }
            let status = conversationStatus(session.shownStatus, sessionID: sessionID)
            onEvent?(.threadUpdated(sessionID: sessionID, update: AgentThreadUpdate(status: status)))
            onEvent?(.threadInvalidated(sessionID: sessionID))
        }
        await refreshBackgroundShells()
    }

    private func requestStatusRefresh() {
        onEvent?(.listInvalidated)
    }

    private func liveTranscript(_ sessionID: String) async throws -> ClaudeLiveTranscript {
        if let existing = live[sessionID] { return existing }
        let loading: Task<HistoryPage, Error>
        if let existing = transcriptLoads[sessionID] { loading = existing }
        else {
            loading = Task { try await savedPage(sessionID) }
            transcriptLoads[sessionID] = loading
        }
        defer { transcriptLoads[sessionID] = nil }
        let saved = try await loading.value
        if let existing = live[sessionID] { return existing }
        let transcript = ClaudeLiveTranscript(history: saved)
        live[sessionID] = transcript
        return transcript
    }

    private func subscribe(sessionID: String, jobID: String) {
        guard subscriptions[sessionID] == nil, subscriptionTasks[sessionID] == nil else { return }
        subscriptionTasks[sessionID] = Task { [weak self] in
            guard let self else { return }
            defer { self.subscriptionTasks[sessionID] = nil }
            var attempt = 0
            while !Task.isCancelled, self.isEnabled, self.backgroundIDs[sessionID] == jobID {
                do {
                    let subscription = try await self.daemon.subscribe(jobID: jobID) { [weak self] data in
                        self?.receiveBackground(data, sessionID: sessionID)
                    } onClose: { [weak self] _ in
                        guard let self, self.subscriptions.removeValue(forKey: sessionID) != nil else { return }
                        self.subscriptionTasks[sessionID] = nil
                        self.subscribe(sessionID: sessionID, jobID: jobID)
                    }
                    guard !Task.isCancelled, self.isEnabled else { subscription.close(); return }
                    self.subscriptions[sessionID] = subscription
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    attempt += 1
                    if attempt == 1 { self.onEvent?(.threadInvalidated(sessionID: sessionID)) }
                    try? await Task.sleep(for: .seconds(min(attempt, 15)))
                }
            }
        }
    }

    private func receiveBackground(_ data: Data, sessionID: String) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String, type != "stream" else { return }
        let state = event["record"] as? [String: Any] ?? event["patch"] as? [String: Any] ?? [:]
        // A blocked patch can omit the dialog, or mean a login or usage limit.
        // Use the same current listing as on relaunch, even mid-turn without a Start hook.
        if type != "settled", state["tempo"] as? String == "blocked" {
            if !hasDecision(sessionID) { requestStatusRefresh() }
            return
        }
        // The daemon's snapshot can stay "active" after a turn ends.
        guard type != "snapshot" else { return }
        guard live[sessionID] != nil else { return requestStatusRefresh() }
        if type == "settled" || state["tempo"] != nil { setTerminalPrompt(nil, sessionID: sessionID) }
        let status: AgentThreadStatus?
        if type == "settled" {
            runningTurns.remove(sessionID)
            resolveDecisions(sessionID: sessionID)
            status = event["outcome"] as? String == "done" ? .done : .stopped
        } else if state["state"] as? String == "done" { status = .done }
        else if state["state"] as? String == "failed" { status = .failed }
        else if state["state"] as? String == "stopped" { status = .stopped }
        else if state["tempo"] as? String == "idle" { status = .idle }
        else if state["tempo"] as? String == "active" { status = .processing }
        else { status = nil }
        if let status { reportStatus(status, sessionID: sessionID) }
    }

    private func hasDecision(_ sessionID: String) -> Bool {
        decisions.values.contains { $0.sessionID == sessionID }
    }

    private func needsInput(_ sessionID: String) -> Bool {
        hasDecision(sessionID) || terminalPrompts[sessionID] != nil || pendingTerminalPrompts[sessionID] != nil
    }

    /// A relaunch misses the original blocked event. Older workers can already
    /// have fallen back to their terminal and have no native hook left to retry.
    private func reconcileTerminalPrompt(_ session: ClaudeBackgroundSession) {
        guard let id = session.sessionID, !hasDecision(id) else { return }
        // A dialog can appear and close while the live stream is disconnected.
        // During either transition, defer to the worker's current status.
        if session.terminalPrompt != nil || liveStatuses[id] == .waiting { liveStatuses[id] = nil }
        setTerminalPrompt(session.terminalPrompt, sessionID: id)
    }

    /// Shows what the session waits for in its terminal as a request Diffs can't answer.
    /// It waits a moment first, while the hook for an approval Claude asks for at the same
    /// time, or the end of the turn, can still come in.
    private func setTerminalPrompt(_ prompt: String?, sessionID: String) {
        guard let prompt else {
            let wasWaiting = needsInput(sessionID)
            pendingTerminalPrompts.removeValue(forKey: sessionID)?.task.cancel()
            showTerminalPrompt(nil, sessionID: sessionID)
            if wasWaiting, !needsInput(sessionID) { switchPermissionModeLater(of: sessionID) }
            return
        }
        guard pendingTerminalPrompts[sessionID]?.prompt != prompt else { return }
        pendingTerminalPrompts.removeValue(forKey: sessionID)?.task.cancel()
        guard terminalPrompts[sessionID] != prompt else { return }
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !Task.isCancelled else { return }
            self.pendingTerminalPrompts[sessionID] = nil
            guard !self.hasDecision(sessionID) else { return }
            self.showTerminalPrompt(prompt, sessionID: sessionID)
        }
        pendingTerminalPrompts[sessionID] = (prompt, task)
    }

    private func showTerminalPrompt(_ prompt: String?, sessionID: String) {
        guard terminalPrompts[sessionID] != prompt else { return }
        terminalPrompts[sessionID] = prompt
        let id = "claude:terminal:" + sessionID
        if let prompt {
            onEvent?(.interactionRequested(AgentInteraction(
                id: id, taskID: "claude:" + sessionID, title: "Continue in Terminal",
                detail: prompt.prefix(1).uppercased() + prompt.dropFirst(), supportsResponse: false
            )))
        } else {
            onEvent?(.interactionResolved(id: id))
        }
    }

    private func closeSubscription(_ sessionID: String) {
        subscriptionTasks.removeValue(forKey: sessionID)?.cancel()
        let connection = subscriptions.removeValue(forKey: sessionID)
        connection?.onClose = nil
        connection?.close()
    }

    private func receiveHook(_ body: Data) async throws -> Data {
        guard let event = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let sessionID = event["session_id"] as? String, UUID(uuidString: sessionID) != nil,
              let name = event["hook_event_name"] as? String else { return Data("{}".utf8) }
        let agentID = event["agent_id"] as? String
        // A call to Diffs’ tools comes right after this hook. A subagent's call
        // is the subagent's own: it can run on while its session is idle.
        if name == "PreToolUse", let toolUseID = event["tool_use_id"] as? String,
           (event["tool_name"] as? String)?.hasPrefix(Self.toolPrefix) == true {
            // Each entry goes when its call comes; this only bounds calls that never did.
            if toolCallSessions.count > 200 { toolCallSessions.removeAll() }
            toolCallSessions[toolUseID] = agentID.map { Self.subagentSessionID(sessionID, agentID: $0) } ?? sessionID
        }
        // Handle decisions independently of transcript loading. After a reconnect
        // Claude may already have saved the question in the last assistant message.
        let asksQuestion = name == "PreToolUse" && event["tool_name"] as? String == "AskUserQuestion"
        if name == "PermissionRequest" || asksQuestion {
            if asksQuestion, agentID == nil, let transcript = try? await liveTranscript(sessionID),
               let id = event["tool_use_id"] as? String, transcript.messages.last?.blocks.contains(where: { $0.id == id }) != true {
                unsavedTurns[sessionID] = nil
                transcript.tool(event)
                onEvent?(.transcriptChanged(sessionID: sessionID))
            }
            return try await requestDecision(event, sessionID: sessionID, eventName: name, agentID: agentID)
        }
        // Subagent messages must not be mistaken for the main conversation's text or questions.
        if agentID != nil, name != "SubagentStart", name != "SubagentStop" { return Data("{}".utf8) }
        let transcript = try await liveTranscript(sessionID)
        // Once the chat moves past an ended turn, that turn's history no longer has all of it.
        if ["UserPromptSubmit", "MessageDisplay", "PreToolUse"].contains(name) { unsavedTurns[sessionID] = nil }
        switch name {
        case "UserPromptSubmit":
            // Claude submits what arrives mid-turn too, such as a background command's notification.
            let isSteer = !runningTurns.insert(sessionID).inserted
            setTerminalPrompt(nil, sessionID: sessionID)
            let text = event["prompt"] as? String ?? ""
            var pending: ClaudeOutgoingPrompt?
            if let index = outgoing[sessionID]?.firstIndex(where: { $0.wireText == text }) {
                pending = outgoing[sessionID]?.remove(at: index)
            }
            // Claude submits injected context and other sessions' messages as prompts too; like its saved history, the chat leaves them out.
            if let shown = pending.map({ (text: $0.displayText, relay: TranscriptRelay?.none) }) ?? ClaudeTranscript.prompt(text) {
                transcript.prompt(shown.text, id: event["prompt_id"] as? String ?? UUID().uuidString, images: pending?.images ?? [], isSteer: isSteer, relay: shown.relay)
            }
            reportStatus(.processing, sessionID: sessionID, startsNewTurn: true)
        case "MessageDisplay": transcript.display(event)
        case "PreToolUse": transcript.tool(event)
        case "Stop":
            transcript.finish(event["last_assistant_message"] as? String ?? "")
            // This turn's Stop record is saved only after this hook returns, so the latest one saved now is older.
            unsavedTurns[sessionID] = UnsavedTurn(previousStop: try? await history.page(sessionID)?.stop)
            endTurn(sessionID: sessionID, keepingSubagents: true)
            reportStatus(.done, sessionID: sessionID)
            onEvent?(.threadInvalidated(sessionID: sessionID))
        case "StopFailure":
            transcript.finish(event["last_assistant_message"] as? String ?? event["error_details"] as? String ?? "Claude could not complete this response.")
            endTurn(sessionID: sessionID, keepingSubagents: true)
            reportStatus(.failed, sessionID: sessionID)
        case "PostCompact": transcript.add(.compacted)
        default: return Data("{}".utf8)
        }
        if name == "UserPromptSubmit" { onEvent?(.threadInvalidated(sessionID: sessionID)) }
        onEvent?(.transcriptChanged(sessionID: sessionID))
        return Data("{}".utf8)
    }

    private func requestDecision(_ event: [String: Any], sessionID: String, eventName: String, agentID: String?) async throws -> Data {
        let input = event["tool_input"] as? [String: Any] ?? [:]
        let tool = event["tool_name"] as? String ?? "Tool"
        let questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { value -> AgentQuestion? in
            guard let question = value["question"] as? String else { return nil }
            return AgentQuestion(id: question, title: question,
                                 options: (value["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String },
                                 allowsMultiple: value["multiSelect"] as? Bool ?? false,
                                 optionDescriptions: AgentQuestion.optionDescriptions(value["options"] as? [[String: Any]] ?? []))
        }
        let id = "claude:" + UUID().uuidString
        let encoded = try JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys])
        let canReview = encoded.count <= 65_536
        let detail = questions.isEmpty
            ? (canReview ? String(decoding: encoded, as: UTF8.self) : "Review this large request in the terminal.")
            : ""
        let asker = agentID == nil ? "" : " for the \((event["agent_type"] as? String).map { "\($0) " } ?? "")subagent"
        let request = AgentInteraction(id: id, taskID: "claude:" + sessionID,
                                       title: questions.isEmpty ? "Allow \(tool)\(asker)?" : "Claude needs your input",
                                       detail: detail, questions: questions, supportsResponse: canReview)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                decisions[id] = ClaudePendingDecision(sessionID: sessionID, agentID: agentID, eventName: eventName, input: encoded, continuation: continuation)
                // Claude reports its own dialog for this request too, which this request answers.
                setTerminalPrompt(nil, sessionID: sessionID)
                onEvent?(.interactionRequested(request))
                onEvent?(.threadUpdated(sessionID: sessionID, update: AgentThreadUpdate(status: .waiting)))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let pending = self.decisions.removeValue(forKey: id) else { return }
                pending.continuation.resume(throwing: CancellationError())
                self.onEvent?(.interactionResolved(id: id))
                self.requestStatusRefresh()
                if !self.needsInput(sessionID) { self.switchPermissionModeLater(of: sessionID) }
            }
        }
    }

    func respond(to interactionID: String, with decision: AgentDecision) async throws {
        guard let pending = decisions.removeValue(forKey: interactionID) else {
            throw IntegrationError(message: "Claude is no longer waiting for this answer.")
        }
        var output: [String: Any] = ["hookEventName": pending.eventName]
        if pending.eventName == "PreToolUse" {
            output["permissionDecision"] = decision.allowed ? "allow" : "deny"
            if decision.allowed {
                var input = (try? JSONSerialization.jsonObject(with: pending.input)) as? [String: Any] ?? [:]
                input["answers"] = decision.answers.mapValues { $0.joined(separator: ", ") }
                output["updatedInput"] = input
            } else { output["permissionDecisionReason"] = "The user declined to answer." }
        } else {
            output["decision"] = ["behavior": decision.allowed ? "allow" : "deny", "message": "Decision from Diffs"]
        }
        let result = try JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output])
        pending.continuation.resume(returning: result)
        onEvent?(.interactionResolved(id: interactionID))
        reportStatus(.processing, sessionID: pending.sessionID)
        // A second, terminal-only dialog may have been hidden by the native one.
        if !hasDecision(pending.sessionID) {
            requestStatusRefresh()
            switchPermissionModeLater(of: pending.sessionID)
        }
    }

    /// Nothing the turn waited for is still asked once it ends or stops. A turn that ends on
    /// its own keeps its background subagents' approvals, since those subagents run on.
    private func endTurn(sessionID: String, keepingSubagents: Bool = false) {
        runningTurns.remove(sessionID)
        resolveDecisions(sessionID: sessionID, keepingSubagents: keepingSubagents)
        if !keepingSubagents { setTerminalPrompt(nil, sessionID: sessionID) }
        else if needsInput(sessionID) { requestStatusRefresh() }
        switchPermissionModeLater(of: sessionID)
    }

    private func resolveDecisions(sessionID: String, keepingSubagents: Bool = false) {
        for (id, decision) in decisions.filter({ $0.value.sessionID == sessionID && !(keepingSubagents && $0.value.agentID != nil) }) {
            decisions[id] = nil
            decision.continuation.resume(returning: Data("{}".utf8))
            onEvent?(.interactionResolved(id: id))
        }
    }

    /// Whether a job was launched with Diffs’ hooks, which carry its chat and
    /// questions here. Claude keeps a job's launch options to restart it with.
    private func hasHooks(jobID: String) async throws -> Bool {
        try await missingLaunchOptions(jobID: jobID).contains("--settings") == false
    }

    /// Diffs’ launch options a job lacks: its hooks' settings, and its tools,
    /// which a job from before Diffs had tools lacks.
    private func missingLaunchOptions(jobID: String) async throws -> [String] {
        let options = try daemon.launchOptions(jobID: jobID)
        let launched = Set(zip(options, options.dropFirst()).map { [$0, $1] })
        let wanted = try await settingsForBridge().arguments
        var missing: [String] = []
        for index in stride(from: 0, to: wanted.count, by: 2) where !launched.contains([wanted[index], wanted[index + 1]]) {
            missing += [wanted[index], wanted[index + 1]]
        }
        return missing
    }

    /// A job started outside Diffs has none of its hooks. Claude restarts a job
    /// with the options it saved for it, in the same conversation, so adding
    /// Diffs’ to them and restarting the job connects it. Restarting ends a
    /// running turn, so a busy job isn't connected until its turn ends.
    private func connectHooks(to thread: AgentThread, jobID: String) async -> Bool {
        if let connecting = hookConnections[thread.sessionID] { return await connecting.value }
        let connecting = Task {
            do { return try await restartWithHooks(thread, jobID: jobID) }
            catch {
                Logger(subsystem: "Diffs", category: "Claude").error("Connecting hooks failed: \(error.localizedDescription)")
                return false
            }
        }
        hookConnections[thread.sessionID] = connecting
        defer { hookConnections[thread.sessionID] = nil }
        return await connecting.value
    }

    private func restartWithHooks(_ thread: AgentThread, jobID: String) async throws -> Bool {
        guard backgroundSessions[thread.sessionID]?.canRestart == true, !needsInput(thread.sessionID) else { return false }
        var options = try daemon.launchOptions(jobID: jobID) + (try await missingLaunchOptions(jobID: jobID))
        // The chat's instructions as they are now: a job from before Diffs’
        // tools was told about the command-line client they replace.
        let text = instructions.text(directory: thread.directory)
        if let index = options.firstIndex(of: "--append-system-prompt"), options.indices.contains(index + 1) {
            options[index + 1] = text
        } else {
            options += ["--append-system-prompt", text]
        }
        if !options.contains(ClaudePermissions.allowBypassFlag) { options.append(ClaudePermissions.allowBypassFlag) }
        guard try await respawn(thread.sessionID, jobID: jobID, options: options),
              try await hasHooks(jobID: jobID) else { return false }
        liveStatuses[thread.sessionID] = backgroundSessions[thread.sessionID]?.shownStatus
        _ = try await liveTranscript(thread.sessionID)
        onEvent?(.transcriptChanged(sessionID: thread.sessionID))
        return true
    }

    /// A Stop hook can precede the last background task finishing. Check
    /// the worker itself before a restart, which would terminate that work.
    private func respawn(_ sessionID: String, jobID: String, options: [String], mode: PermissionMode? = nil) async throws -> Bool {
        let sessions = try await Self.backgroundSessions(daemon: daemon)
        guard let worker = sessions.first(where: { $0.id == jobID && $0.sessionID == sessionID }),
              worker.canRestart, let pid = worker.pid, !isTurnRunning(sessionID),
              mode == nil || pendingPermissionModes[sessionID] == mode else { return false }
        try ClaudePermissionPrompts.accept(configDirectory: configDirectory)
        try await daemon.withLaunchOptions(options, jobID: jobID, replacing: pid) {
            _ = try await IntegrationProcess.run("claude", arguments: ["respawn", jobID])
            try await AgentProcessExit.wait(for: pid)
            backgroundSessions[sessionID] = try await runningSession(jobID: jobID)
        }
        return true
    }

    // MARK: - Permission modes

    private func isTurnRunning(_ sessionID: String) -> Bool {
        let status = liveStatuses[sessionID] ?? backgroundSessions[sessionID]?.threadStatus
        return runningTurns.contains(sessionID) || needsInput(sessionID) || status?.isWorking == true
    }

    /// The queue and the Stop hook may both wake up to apply the same
    /// choice. Wait for the existing operation before sending a follow-up.
    private func switchPermissionMode(of sessionID: String) async throws {
        if let switching = permissionSwitches[sessionID] { return try await switching.value }
        guard pendingPermissionModes[sessionID] != nil, !needsInput(sessionID) else { return }
        let switching = Task {
            defer { permissionSwitches[sessionID] = nil }
            while let mode = pendingPermissionModes[sessionID], !needsInput(sessionID) {
                try await applyPermissionMode(mode, to: sessionID)
                // The same choice is still pending if the worker was busy.
                if pendingPermissionModes[sessionID] == mode { return }
            }
        }
        permissionSwitches[sessionID] = switching
        try await switching.value
    }

    /// Other changes may cycle through broader modes or restart the worker.
    /// Only an explicit Full Access choice can switch during a turn.
    private func applyPermissionMode(_ mode: PermissionMode, to sessionID: String) async throws {
        do {
            guard let jobID = backgroundIDs[sessionID] else { throw IntegrationError(message: "Claude is not connected.") }
            let options = try daemon.launchOptions(jobID: jobID)
            let needsRestart = mode == .fullAccess && !ClaudePermissions.canBypass(options)
            if isTurnRunning(sessionID), mode != .fullAccess || needsRestart { return }
            if needsRestart {
                let updated = ClaudePermissions.options(options, launchingIn: mode)
                guard try await respawn(sessionID, jobID: jobID, options: updated, mode: mode) else { return }
                if liveStatuses[sessionID] != nil { liveStatuses[sessionID] = backgroundSessions[sessionID]?.shownStatus }
            } else {
                guard try await cyclePermissionMode(to: mode, sessionID: sessionID, jobID: jobID) else { return }
            }
        } catch {
            if pendingPermissionModes[sessionID] == mode { pendingPermissionModes[sessionID] = nil }
            onEvent?(.threadInvalidated(sessionID: sessionID))
            throw error
        }
        if pendingPermissionModes[sessionID] == mode { pendingPermissionModes[sessionID] = nil }
        onEvent?(.threadInvalidated(sessionID: sessionID))
    }

    /// Retry once Claude has finished handling a decision or ending a turn.
    private func switchPermissionModeLater(of sessionID: String) {
        guard pendingPermissionModes[sessionID] != nil else { return }
        Task {
            // The turn's Stop hooks finish first.
            try? await Task.sleep(for: .seconds(1))
            do { try await switchPermissionMode(of: sessionID) }
            catch { Logger(subsystem: "Diffs", category: "Claude").error("Switching permission mode failed: \(error.localizedDescription)") }
        }
    }

    /// Presses Shift+Tab until the job runs in the mode, as its saved options record it.
    private func cyclePermissionMode(to mode: PermissionMode, sessionID: String, jobID: String) async throws -> Bool {
        for _ in 0..<ClaudePermissions.cycleLength {
            let options = try daemon.launchOptions(jobID: jobID)
            if ClaudePermissions.launchedMode(options) == mode { return true }
            // A dialog can take focus between key presses. Leave it to the user.
            let sent = try await daemon.cyclePermissionMode(jobID: jobID) {
                pendingPermissionModes[sessionID] == mode && !needsInput(sessionID)
            }
            guard sent else { return false }
            // Claude saves the mode it switched to with the job's options.
            for _ in 0..<20 where (try? daemon.launchOptions(jobID: jobID)) == options {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        guard ClaudePermissions.launchedMode(try daemon.launchOptions(jobID: jobID)) == mode else {
            throw IntegrationError(message: "Claude couldn’t switch to that permission mode.")
        }
        return true
    }

    /// The files a job launches with to reach Diffs: the settings that send
    /// its hooks, and Diffs’ tools, which it may call without asking.
    struct LaunchFiles {
        let settings: URL
        let tools: URL

        var arguments: [String] { ["--settings", settings.path, "--mcp-config", tools.path] }
    }

    /// What Claude names Diffs’ tools, and the permission rule that allows them all.
    private static let toolRule = "mcp__\(ToolServer.name)"
    private static let toolPrefix = toolRule + "__"

    /// The launch files, pointing at the bridge's current endpoint.
    private func settingsForBridge() async throws -> LaunchFiles {
        let endpoint = try await bridge.start()
        if let launchSettings, launchSettings.endpoint == endpoint { return launchSettings.files }
        let events = ["UserPromptSubmit", "MessageDisplay", "Stop", "StopFailure", "SubagentStart", "SubagentStop", "PreCompact", "PostCompact"]
        let hook: [String: Any] = ["type": "http", "url": endpoint.url("claude"), "headers": ["Authorization": endpoint.authorization], "timeout": 600]
        let decisionHook = try ClaudeDecisionHook.settings(bridge: bridge, endpoint: endpoint)
        var hooks: [String: [[String: Any]]] = Dictionary(uniqueKeysWithValues: events.map { ($0, [["hooks": [hook]]]) })
        hooks["PermissionRequest"] = [["hooks": [decisionHook]]]
        hooks["PreToolUse"] = [
            ["matcher": "AskUserQuestion", "hooks": [decisionHook]],
            ["matcher": "^(?!AskUserQuestion$).*", "hooks": [hook]]
        ]
        let settings = try bridge.writePrivateFile([
            "hooks": hooks,
            "permissions": ["allow": [Self.toolRule]],
            "env": ["CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF": "1"],
            // Where a chat works is the user's choice when starting it: a new
            // worktree from what the project has checked out, as Codex's are,
            // rather than from the remote's default branch, or else the
            // project folder, which Claude's own isolation would keep it out of.
            "worktree": ["baseRef": "head", "bgIsolation": "none"]
        ], named: "settings.json")
        let server: [String: Any] = ["type": "http", "url": endpoint.url("mcp"), "headers": ["Authorization": endpoint.authorization]]
        let tools = try bridge.writePrivateFile(["mcpServers": [ToolServer.name: server]], named: "mcp.json")
        let files = LaunchFiles(settings: settings, tools: tools)
        launchSettings = (endpoint, files)
        return files
    }

    func toolCallSession(meta: [String: Any]) -> String? {
        (meta["claudecode/toolUseId"] as? String).flatMap { toolCallSessions.removeValue(forKey: $0) }
    }

    /// Keep the underlying activity separate from the requests that take precedence over it.
    private func reportStatus(_ status: AgentThreadStatus, sessionID: String, startsNewTurn: Bool = false) {
        // A hook can reconnect before anyone opens this chat. Until then the
        // job listing is the only source of subsequent activity changes.
        if live[sessionID] != nil { liveStatuses[sessionID] = status }
        let update = AgentThreadUpdate(status: conversationStatus(status, sessionID: sessionID),
                                       updatedAt: startsNewTurn ? .now : nil, startsNewTurn: startsNewTurn)
        onEvent?(.threadUpdated(sessionID: sessionID, update: update))
    }

    /// Starting a worker is not starting a conversation turn, and a question or
    /// approval Diffs is holding outranks the worker's own activity.
    private func conversationStatus(_ status: AgentThreadStatus, sessionID: String) -> AgentThreadStatus {
        if needsInput(sessionID) { return .waiting }
        if status == .processing, live[sessionID]?.messages.isEmpty == true,
           outgoing[sessionID]?.isEmpty != false { return .idle }
        return status
    }

    private func withStatus(_ source: AgentThread) -> AgentThread {
        var thread = source
        let session = backgroundSessions[thread.sessionID]
        thread.status = conversationStatus(liveStatuses[source.sessionID] ?? session?.shownStatus ?? .unknown, sessionID: source.sessionID)
        // Background metadata supplies the worker’s current project directory.
        if let directory = session?.cwd, !directory.isEmpty {
            if thread.directory.isEmpty { thread.directory = directory }
            if thread.projectDirectory == nil { thread.projectDirectory = directory }
        }
        if let override = settingsOverrides[thread.sessionID] {
            if let applied = override.applied(to: thread) { thread = applied }
            else { settingsOverrides[thread.sessionID] = nil }
        }
        // A job's saved options hold its current mode, which its transcript records only on resume.
        if let id = backgroundIDs[thread.sessionID], let options = try? daemon.launchOptions(jobID: id) {
            thread.permissionMode = ClaudePermissions.launchedMode(options) ?? thread.permissionMode
            thread.permissionModesNeedingRestart = ClaudePermissions.canBypass(options) ? [] : [.fullAccess]
        }
        thread.pendingPermissionMode = pendingPermissionModes[thread.sessionID]
        if let model = thread.model, thread.contextUsage != nil {
            thread.contextUsage?.window = contextWindows[model]
            if thread.contextUsage?.window == nil { requestContextWindow(for: thread) }
        }
        return thread
    }

    /// Asks Claude once for the window of the model a thread runs, and lists
    /// the threads again when it answers.
    private func requestContextWindow(for thread: AgentThread) {
        guard let model = thread.model, askedContextWindows.insert(model).inserted else { return }
        Task {
            guard await contextWindow(for: thread) != nil else { return }
            onEvent?(.listInvalidated)
        }
    }

}
