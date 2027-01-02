import Foundation
import OSLog

/// Grok Build, formerly the Cursor CLI, through `grok acp`, its Agent
/// Client Protocol server. Grok is the agent: it owns the conversations, tools,
/// models and sign-in, saved where its terminal app reads them too. Diffs
/// opens a session to show or prompt a chat, which replays its saved
/// conversation, and closes it when the chat settles. What ACP lacks, forks,
/// rewinds, names and deletion, goes through Grok's own `_x.ai/` methods on the
/// same connection.
@MainActor
final class GrokAgentAdapter: AgentProviderAdapter {
    let provider = AgentProvider.grok
    let capabilities: AgentCapabilities = [.sideChatImages]
    var onEvent: ((AgentEvent) -> Void)?
    private(set) var defaultSettings: TaskStartSettings?

    private let connection = ACPConnection(
        agent: AgentProvider.grok.name, command: AgentProvider.grok.command,
        folder: HostStorage.directory.appending(path: "Grok", directoryHint: .isDirectory))
    var agentPIDs: [pid_t] { connection.serverPID.map { [$0] } ?? [] }
    private let instructions: AgentInstructions
    private let bridge: AgentBridgeServer
    private let permissionModes = GrokPermissionModes()
    private var sessions: [String: Session] = [:]
    private var opening: [String: Task<Session, Error>] = [:]
    /// Short-lived generation sessions never join the chat list or receive tool permissions.
    private var textOutputs: [String: String] = [:]
    private var decisions: [String: Pending] = [:]
    /// The chats last listed, which hold while the server rests.
    private var listedThreads: [String: AgentThread] = [:]
    private var listedAt: Date?
    /// Side chats by session ID: the session they ask about, and how many
    /// messages they took from it, which they don't show.
    private var sideChats: [String: (parentID: String, inherited: Int)] = [:]
    /// Side chats whose first prompt hasn't marked where they begin yet.
    private var unmarkedSideChats: Set<String> = []
    /// Calls of Diffs’ tools under way, by Grok's tool call ID, with the session making each.
    private var toolCalls: [String: String] = [:]
    private var commands: [AgentSkill] = []
    /// The models Grok last listed, and the context window and reasoning efforts of each.
    private var listedModels: [AgentModel] = []
    private var contextWindows: [String: Int] = [:]
    private var reasoningEfforts: [String: [String]] = [:]
    private var isEnabled = true

    private let log = Logger(subsystem: "Diffs", category: "Grok")

    private final class Session {
        let directory: String
        var conversation: ACPConversation
        var status: AgentThreadStatus = .idle
        var model: String?
        var reasoningEffort: String?
        var contextUsage: AgentContextUsage?
        var title: String?
        /// A name to give the chat once Grok has named it after its first prompt.
        var pendingTitle: String?
        /// Prompts the server hasn't finished: one sent while it works waits its turn.
        var prompts = 0
        /// True while `session/load` is replaying the saved conversation.
        var isLoading = false
        /// True once the server that had the session open was stopped for going unused. It still
        /// shows the chat, and is loaded again to prompt it.
        var isResting = false

        var isWorking: Bool { prompts > 0 || status.isWorking }

        init(id: String, directory: String) {
            self.directory = directory
            conversation = ACPConversation(sessionID: id)
        }
    }

    private struct Pending {
        let request: ACPRequest
        let decision: ACPDecision
        let sessionID: String
    }

    init(bridge: AgentBridgeServer, instructions: AgentInstructions) {
        self.bridge = bridge
        self.instructions = instructions
        connection.onNotification = { [weak self] method, params in self?.receive(method, params) }
        connection.onRequest = { [weak self] request in self?.receive(request) }
        connection.onClose = { [weak self] in self?.closed() }
        connection.canRest = { [weak self] in self?.isUnused ?? true }
    }

    // MARK: - Listing

    func listThreads() async throws -> [AgentThread] {
        // A resting server isn't started only to list what it listed within the day,
        // unless Grok's store changed since, as when its own app made or renamed a chat.
        if let listedAt, let restingSince = connection.restingSince, listedAt.timeIntervalSinceNow > -24 * 60 * 60,
           Self.storeModified.map({ $0 < restingSince }) ?? false {
            return listedThreads.values.map(describe)
        }
        try await start()
        var rows: [AgentThread] = []
        var cursor: String?
        repeat {
            var params: [String: Any] = [:]
            if let cursor { params["cursor"] = cursor }
            let page = try await connection.request("session/list", params)
            rows += (page["sessions"] as? [[String: Any]] ?? []).compactMap(baseThread)
            cursor = page["nextCursor"] as? String
        } while cursor != nil
        var listed = Dictionary(rows.map { ($0.sessionID, $0) }) { first, _ in first }
        // Keep chats created while this listed, and side chats, which Grok lists as chats of their own.
        for (id, thread) in listedThreads where listed[id] == nil && sessions[id] != nil { listed[id] = thread }
        listedThreads = listed
        listedAt = .now
        return listed.values.filter { sideChats[$0.sessionID] == nil }.map(describe)
    }

    func readThread(_ sessionID: String) async throws -> AgentThread? {
        if let base = listedThreads[sessionID] { return describe(base) }
        return try await listThreads().first { $0.sessionID == sessionID }
    }

    private func baseThread(_ row: [String: Any]) -> AgentThread? {
        guard let id = row["sessionId"] as? String,
              let directory = row["cwd"] as? String, directory != connection.folder.filePath else { return nil }
        let reported = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let updated = (row["updatedAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
        return AgentThread(
            sessionID: id, provider: .grok, title: reported.isEmpty ? "New \(provider.name) chat" : reported,
            directory: directory, updatedAt: updated ?? .now, status: .unknown, isMainTask: true,
            hasProviderTitle: !reported.isEmpty)
    }

    /// The thread with what its open session reports.
    private func describe(_ source: AgentThread) -> AgentThread {
        var thread = source
        thread.permissionMode = permissionModes[thread.sessionID]
        if let sideChat = sideChats[thread.sessionID] {
            thread.title = "Side Chat"
            thread.hasProviderTitle = true
            thread.isMainTask = false
            thread.sideChatParentSessionID = sideChat.parentID
        }
        guard let session = sessions[thread.sessionID] else { return thread }
        if let title = session.title, !thread.isSideChat {
            thread.title = title
            thread.hasProviderTitle = true
        }
        thread.status = session.status
        thread.model = session.model
        thread.reasoningEffort = session.reasoningEffort
        thread.contextUsage = session.contextUsage
        return thread
    }

    // MARK: - Sessions

    func openConversation(_ thread: AgentThread) async throws {
        _ = try await session(of: thread)
    }

    /// The thread's session, loaded in the server, which replays its conversation first.
    /// One left from before the server rested will do to show the chat, but not to work in it.
    private func session(of thread: AgentThread, toWork: Bool = false) async throws -> Session {
        if toWork { try await start() }
        if let task = opening[thread.sessionID] { return try await task.value }
        let rested = sessions[thread.sessionID]
        if let rested, !(toWork && rested.isResting) { return rested }
        let id = thread.sessionID
        let task = Task { () throws -> Session in
            try await start()
            let session = Session(id: id, directory: thread.directory)
            session.isLoading = true
            if let rested {
                session.status = rested.status
                session.contextUsage = rested.contextUsage
                session.title = rested.title
                session.pendingTitle = rested.pendingTitle
            }
            // The replay arrives before the reply, as updates for the session.
            sessions[id] = session
            do {
                let reply = try await connection.request("session/load", [
                    "sessionId": id, "cwd": thread.directory, "mcpServers": try await toolServers(),
                    "_meta": Self.meta(for: permissionModes[id]),
                ], timeout: .seconds(120))
                session.isLoading = false
                receiveSessionModels(reply)
                apply(reply["configOptions"], to: session)
            } catch {
                session.isLoading = false
                if sessions[id] === session { sessions[id] = rested }
                throw error
            }
            return session
        }
        opening[id] = task
        defer { opening[id] = nil }
        let session = try await task.value
        onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(status: session.status)))
        onEvent?(.transcriptChanged(sessionID: id))
        onEvent?(.threadInvalidated(sessionID: id))
        return session
    }

    /// Diffs’ tools, as a session's MCP servers.
    private func toolServers() async throws -> [[String: Any]] {
        let tools = try await bridge.toolServer()
        return [["type": "http", "name": ToolServer.name, "url": tools.url, "headers": [["name": "Authorization", "value": tools.authorization]]]]
    }

    /// Grok doesn't say which session calls a tool, so a call with nothing
    /// else to tell it by is the one session's that's calling one of Diffs’ tools.
    func toolCallSession(meta: [String: Any]) -> String? {
        guard Set(meta.keys).isSubset(of: ["progressToken"]) else { return nil }
        let callers = Set(toolCalls.values)
        return callers.count == 1 ? callers.first : nil
    }

    func generateText(_ input: AgentTextRequest, model: String) async throws -> String {
        try await start()
        let reply = try await connection.request("session/new", [
            "cwd": connection.folder.filePath, "mcpServers": [],
            "_meta": ["rules": "Return only JSON. Never use tools or access files."],
        ], timeout: .seconds(30))
        guard let id = reply["sessionId"] as? String else { throw IntegrationError(message: "\(provider.name) didn’t start a session.") }
        receiveSessionModels(reply)
        textOutputs[id] = ""
        defer {
            textOutputs[id] = nil
            Task { [connection] in _ = try? await connection.request("_x.ai/session/delete", ["sessionId": id], timeout: .seconds(10)) }
        }
        try await connection.request("session/set_config_option", ["sessionId": id, "configId": "model", "value": model], timeout: .seconds(10))
        let result = try await connection.request("session/prompt", [
            "sessionId": id, "prompt": [["type": "text", "text": input.prompt]],
        ], timeout: .seconds(60))
        guard result["stopReason"] as? String == "end_turn", let text = textOutputs[id] else {
            throw IntegrationError(message: "\(provider.name) couldn’t generate text.")
        }
        return text
    }

    func createThread(directory: String, settings: TaskStartSettings?, title: String?, worktree request: AgentWorktree?) async throws -> AgentThread {
        try await start()
        let worktree = try await request?.make(of: directory, in: Self.home)
        let cwd = worktree?.filePath ?? directory
        let mode = settings?.permissionMode ?? .supervised
        let reply: [String: Any]
        do {
            // Grok keeps the rules with the session, for every later load.
            var meta = Self.meta(for: mode)
            meta["rules"] = instructions.text(directory: cwd)
            reply = try await connection.request("session/new", [
                "cwd": cwd, "mcpServers": try await toolServers(),
                "additionalDirectories": instructions.otherFolders(for: cwd), "_meta": meta,
            ])
        } catch {
            if let worktree { await AgentWorktree.remove(worktree, of: directory) }
            throw error
        }
        guard let id = reply["sessionId"] as? String else { throw IntegrationError(message: "\(provider.name) didn’t start a session.") }
        let session = Session(id: id, directory: cwd)
        receiveSessionModels(reply)
        apply(reply["configOptions"], to: session)
        sessions[id] = session
        permissionModes[id] = mode
        if let model = settings?.model {
            try await apply(.model(model, reasoningEffort: settings?.reasoningEffort), to: id, in: session)
        }
        // Grok names a chat after its first prompt, so a name given now waits for that.
        session.pendingTitle = title
        let base = AgentThread(
            sessionID: id, provider: .grok, title: title ?? "New \(provider.name) chat", directory: cwd,
            updatedAt: .now, status: .idle, isMainTask: true, hasProviderTitle: title != nil, projectDirectory: directory)
        listedThreads[id] = base
        return describe(base)
    }

    /// When Grok's store of chats last changed.
    private static var storeModified: Date? {
        let store = home.appending(path: "agent-host/data.sqlite")
        return (try? store.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Grok's app data, where Diffs makes its chats' worktrees.
    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: ".grok", directoryHint: .isDirectory) }

    /// How a session asks before acting, as `session/new`, `session/load` and
    /// `session/resume` set it. Full Access also has Diffs allow whatever it still asks.
    private static func meta(for mode: PermissionMode?) -> [String: Any] {
        switch mode {
        case .auto: ["autoMode": true, "yoloMode": false]
        case .fullAccess: ["yoloMode": true]
        case .supervised, .acceptEdits, nil: ["autoMode": false, "yoloMode": false]
        }
    }

    /// Closes the session in the server; a turn in progress ends with it.
    func stopThread(_ thread: AgentThread) async throws {
        opening[thread.sessionID]?.cancel()
        withdrawDecisions(of: thread.sessionID)
        guard sessions.removeValue(forKey: thread.sessionID) != nil else { return }
        toolCalls = toolCalls.filter { $0.value != thread.sessionID }
        _ = try? await connection.request("session/close", ["sessionId": thread.sessionID], timeout: .seconds(10))
        onEvent?(.threadUpdated(sessionID: thread.sessionID, update: AgentThreadUpdate(status: .unknown)))
    }

    func renameThread(_ thread: AgentThread, to title: String, automatic: Bool) async throws {
        // A first native title can still arrive after this rename.
        if let session = sessions[thread.sessionID], session.pendingTitle != nil || (session.title == nil && !thread.hasProviderTitle) {
            session.pendingTitle = title
        }
        try await name(thread.sessionID, title)
    }

    private func name(_ id: String, _ title: String) async throws {
        try await start()
        try await connection.request("_x.ai/session/rename", ["sessionId": id, "title": title])
        sessions[id]?.title = title
        listedThreads[id]?.title = title
        listedThreads[id]?.hasProviderTitle = true
        onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(title: title)))
    }

    func deleteThread(_ thread: AgentThread) async throws {
        try await stopThread(thread)
        try await start()
        try await connection.request("_x.ai/session/delete", ["sessionId": thread.sessionID])
        listedThreads[thread.sessionID] = nil
        permissionModes[thread.sessionID] = nil
        onEvent?(.threadDeleted(sessionID: thread.sessionID))
        onEvent?(.listInvalidated)
    }

    /// Grok copies the whole conversation, and the copy is rewound to before
    /// the prompt. A fork before the first prompt has nothing to copy, so it's a new chat.
    func forkThread(_ thread: AgentThread, before messageID: String?) async throws -> AgentThread {
        let ordinal = try messageID.map(promptOrdinal)
        guard ordinal != 1 else {
            let settings = TaskStartSettings(model: thread.model, reasoningEffort: thread.reasoningEffort, permissionMode: thread.permissionMode)
            return try await createThread(directory: thread.directory, settings: settings, title: thread.forkTitle, worktree: nil)
        }
        let id = try await copy(thread)
        if let ordinal {
            do {
                try await rewindSaved(id, in: thread.directory, toBefore: ordinal)
            } catch {
                _ = try? await connection.request("_x.ai/session/delete", ["sessionId": id])
                throw error
            }
        }
        try await name(id, thread.forkTitle)
        let base = AgentThread(
            sessionID: id, provider: .grok, title: thread.forkTitle, directory: thread.directory, updatedAt: .now,
            status: .unknown, isMainTask: true, hasProviderTitle: true, projectDirectory: thread.projectDirectory)
        listedThreads[id] = base
        onEvent?(.listInvalidated)
        return describe(base)
    }

    /// A copy of the whole conversation, which keeps the rules it was started with.
    private func copy(_ thread: AgentThread) async throws -> String {
        try await start()
        let reply = try await connection.request("_x.ai/session/fork", [
            "sourceSessionId": thread.sessionID, "sourceCwd": thread.directory, "newCwd": thread.directory,
        ])
        guard let id = reply["newSessionId"] as? String else { throw IntegrationError(message: "\(provider.name) didn’t fork the chat.") }
        permissionModes[id] = permissionModes[thread.sessionID]
        return id
    }

    /// Rewinds a saved conversation to before a prompt, keeping files as they
    /// are. Grok rewinds only a session it has open, so it's opened without its replay.
    private func rewindSaved(_ id: String, in directory: String, toBefore ordinal: Int) async throws {
        let wasOpen = sessions[id] != nil
        try await connection.request("session/resume", ["sessionId": id, "cwd": directory, "mcpServers": try await toolServers()])
        defer {
            if !wasOpen { Task { [connection] in _ = try? await connection.request("session/close", ["sessionId": id], timeout: .seconds(10)) } }
        }
        let reply = try await connection.request("_x.ai/rewind/execute", [
            "sessionId": id, "targetPromptIndex": ordinal - 1, "mode": "conversation_only", "force": true,
        ])
        guard reply["success"] as? Bool == true else {
            throw IntegrationError(message: reply["error"] as? String ?? "\(provider.name) couldn’t rewind the chat.")
        }
    }

    /// A side chat is a copy of the conversation so far, told with its first
    /// prompt that what it inherited is only for reference. It shows only what
    /// it's asked, and is deleted when it ends.
    func startSideChat(of thread: AgentThread) async throws -> AgentThread {
        let id = try await copy(thread)
        _ = try? await connection.request("_x.ai/session/rename", ["sessionId": id, "title": "Side chat · \(thread.title)"])
        sideChats[id] = (thread.sessionID, 0)
        unmarkedSideChats.insert(id)
        let sideChat = AgentThread(sessionID: id, provider: .grok, title: "Side Chat", directory: thread.directory,
                                   updatedAt: .now, status: .unknown, projectDirectory: thread.projectDirectory)
        listedThreads[id] = sideChat
        let session = try await session(of: sideChat)
        sideChats[id]?.inherited = session.conversation.count
        onEvent?(.transcriptChanged(sessionID: id))
        return describe(sideChat)
    }

    func endSideChat(_ thread: AgentThread) async {
        guard sideChats[thread.sessionID] != nil else { return }
        try? await deleteThread(thread)
        sideChats[thread.sessionID] = nil
        unmarkedSideChats.remove(thread.sessionID)
    }

    /// Rewinds the conversation only, keeping files as they are, and loads it again.
    func rewind(_ thread: AgentThread, before messageID: String) async throws -> [TranscriptMessage] {
        guard sessions[thread.sessionID]?.isWorking != true else {
            throw IntegrationError(message: "Wait for \(provider.name) to finish or stop it before editing a message.")
        }
        try await start()
        try await rewindSaved(thread.sessionID, in: thread.directory, toBefore: try promptOrdinal(messageID))
        try await stopThread(thread)
        return try await historyPage(for: thread, before: nil, preview: nil).messages
    }

    private func promptOrdinal(_ messageID: String) throws -> Int {
        guard let ordinal = ACPConversation.ordinal(ofPrompt: messageID) else {
            throw IntegrationError(message: "That message can’t be edited.")
        }
        return ordinal
    }

    /// The terminal app takes the conversation over, so the server lets it go
    /// and loads it again, with what the terminal added, when the chat next needs it.
    func prepareLaunch(for thread: AgentThread) async throws -> AgentLaunch {
        guard UUID(uuidString: thread.sessionID) != nil else { throw IntegrationError(message: "Invalid \(provider.name) session identifier.") }
        try await stopThread(thread)
        return AgentLaunch(executable: provider.command, arguments: ["--resume", thread.sessionID])
    }

    // MARK: - Conversation

    func historyPage(for thread: AgentThread, before: HistoryCursor?,
                     preview: ((HistoryPage) async -> Void)?) async throws -> HistoryPage {
        let end: Int?
        if case .acp(let position) = before { end = position } else { end = nil }
        let session = try await session(of: thread)
        return try session.conversation.page(before: end, excluding: sideChats[thread.sessionID]?.inherited ?? 0)
    }

    /// Only the images of prompts sent from Diffs while the chat has been open: a replay has none.
    func promptImages(of thread: AgentThread, messageID: String, only index: Int?) async throws -> [Data] {
        let files = sessions[thread.sessionID]?.conversation.files(ofPrompt: messageID) ?? []
        return try ACPConversation.readImages(files, only: index)
    }

    /// Starts a turn. One sent while Grok works waits for the turn in progress to end.
    func sendPrompt(_ text: String, images: [URL], to thread: AgentThread) async throws {
        let session = try await session(of: thread, toWork: true)
        let id = thread.sessionID
        let content = try ACPPrompt.content(text, images: images, marksSideChat: unmarkedSideChats.remove(id) != nil)
        let isSteer = session.isWorking
        if !session.conversation.hasPrompts, session.pendingTitle == nil { session.pendingTitle = ACPPrompt.title(ofRelayed: text) }
        session.conversation.send(text, images: images, isSteer: isSteer, startedAt: isSteer ? nil : .now)
        session.prompts += 1
        if !isSteer { update(session, id: id, status: .processing) }
        onEvent?(.transcriptChanged(sessionID: id))
        Task { [weak self] in
            var status = AgentThreadStatus.done
            var reply: [String: Any]?
            do {
                reply = try await self?.connection.request("session/prompt", ["sessionId": id, "prompt": content], timeout: nil)
                if reply?["stopReason"] as? String == "cancelled" { status = .stopped }
            } catch {
                self?.log.error("A Grok turn failed: \(error.localizedDescription, privacy: .public)")
                status = .failed
                if session.conversation.apply(["sessionUpdate": "agent_message_chunk",
                                               "content": ["type": "text", "text": "\n\n\(AgentProvider.grok.name) stopped: \(error.localizedDescription)"]]) {
                    self?.onEvent?(.transcriptChanged(sessionID: id))
                }
            }
            guard let self, self.sessions[id] === session else { return }
            if let tokens = (reply?["_meta"] as? [String: Any])?["totalTokens"] as? Int {
                let model = (reply?["_meta"] as? [String: Any])?["modelId"] as? String ?? session.model
                session.contextUsage = AgentContextUsage(tokens: tokens, window: model.flatMap { self.contextWindows[$0] })
                self.onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(contextUsage: session.contextUsage)))
            }
            session.prompts -= 1
            guard session.prompts == 0 else { return }
            if status == .stopped {
                session.conversation.stop()
                self.onEvent?(.transcriptChanged(sessionID: id))
            }
            self.update(session, id: id, status: status)
        }
    }

    func interrupt(_ thread: AgentThread) async throws {
        withdrawDecisions(of: thread.sessionID)
        guard sessions[thread.sessionID] != nil else { return }
        connection.notify("session/cancel", ["sessionId": thread.sessionID])
    }

    /// Cancelling also stops the session's subagents and background tasks.
    func endBackgroundWork(_ thread: AgentThread) async throws {
        try await interrupt(thread)
    }

    func respond(to interactionID: String, with decision: AgentDecision) async throws {
        guard let pending = decisions.removeValue(forKey: interactionID) else {
            throw IntegrationError(message: "\(provider.name) is no longer waiting for this answer.")
        }
        connection.respond(to: pending.request, with: pending.decision.result(for: decision))
        onEvent?(.interactionResolved(id: interactionID))
        if let session = sessions[pending.sessionID], !decisions.values.contains(where: { $0.sessionID == pending.sessionID }) {
            update(session, id: pending.sessionID, status: .processing)
        }
    }

    // MARK: - Models and settings

    func accountUsage() async throws -> AgentUsageSnapshot {
        try await GrokUsageReader.read()
    }

    func models() async throws -> [AgentModel] {
        if !listedModels.isEmpty, connection.restingSince != nil { return listedModels }
        try await start()
        receiveInitializeModels()
        // Older Grok listed models only as `_x.ai/models/update`.
        for _ in 0..<50 where listedModels.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        return listedModels
    }

    /// The catalog `initialize` reports in `_meta.modelState`. Later session
    /// catalogs can replace the list; the new-chat model stays this account default.
    private func receiveInitializeModels() {
        guard let meta = connection.initializeResult["_meta"] as? [String: Any],
              let state = meta["modelState"] as? [String: Any] else { return }
        if listedModels.isEmpty { receiveModels(state) }
        if defaultSettings == nil, let current = state["currentModelId"] as? String {
            defaultSettings = TaskStartSettings(model: current, isFastMode: false)
        }
    }

    /// The catalog a `session/new` or `session/load` reply carries. Its
    /// `currentModelId` is that session's model, not the account default.
    private func receiveSessionModels(_ reply: [String: Any]) {
        guard let models = reply["models"] as? [String: Any] else { return }
        receiveModels(models)
    }

    /// Grok's model catalog: the models the account can use.
    private func receiveModels(_ params: [String: Any]) {
        let available = params["availableModels"] as? [[String: Any]] ?? []
        guard !available.isEmpty else { return }
        listedModels = available.compactMap { row in
            guard let id = row["modelId"] as? String else { return nil }
            let meta = row["_meta"] as? [String: Any]
            if let window = meta?["totalContextTokens"] as? Int { contextWindows[id] = window }
            let efforts = (meta?["reasoningEfforts"] as? [[String: Any]])?.compactMap { $0["value"] as? String } ?? []
            if !efforts.isEmpty { reasoningEfforts[id] = efforts }
            return AgentModel(id: id, resolvedID: id, name: row["name"] as? String ?? id, summary: row["description"] as? String ?? "",
                              reasoningEfforts: reasoningEfforts[id] ?? [], supportsFastMode: false,
                              permissionModes: [.supervised, .auto, .fullAccess])
        }
    }

    /// A session's settings as its config options report them: its model, and
    /// its reasoning effort on a model that has one.
    private func apply(_ options: Any?, to session: Session) {
        guard let options = options as? [[String: Any]] else { return }
        func option(_ id: String) -> [String: Any]? { options.first { $0["id"] as? String == id } }
        session.model = option("model")?["currentValue"] as? String
        let effort = option("reasoning_effort")
        session.reasoningEffort = effort?["currentValue"] as? String
        if let model = session.model, let values = (effort?["options"] as? [[String: Any]])?.compactMap({ $0["value"] as? String }),
           reasoningEfforts[model] != values {
            reasoningEfforts[model] = values
            for index in listedModels.indices where listedModels[index].id == model { listedModels[index].reasoningEfforts = values }
        }
    }

    func changeSettings(_ change: AgentSettingsChange, of thread: AgentThread) async throws {
        if case .permissionMode(let mode) = change, sessions[thread.sessionID] == nil {
            // A chat not open takes its mode when it's next loaded.
            permissionModes[thread.sessionID] = mode
            onEvent?(.threadInvalidated(sessionID: thread.sessionID))
            return
        }
        let session = try await session(of: thread, toWork: true)
        try await apply(change, to: thread.sessionID, in: session)
    }

    private func apply(_ change: AgentSettingsChange, to id: String, in session: Session) async throws {
        switch change {
        case .model(let model, let reasoningEffort):
            try await setOption("model", to: model, of: id, in: session)
            if let reasoningEffort, session.reasoningEffort != nil {
                try await setOption("reasoning_effort", to: reasoningEffort, of: id, in: session)
            }
        case .fastMode(let isOn):
            // Grok is never in fast mode, so turning it off changes nothing.
            guard isOn else { return }
            throw IntegrationError(message: "\(provider.name) has no fast mode.")
        case .permissionMode(let mode):
            try await connection.request("session/resume", [
                "sessionId": id, "cwd": session.directory, "mcpServers": try await toolServers(), "_meta": Self.meta(for: mode),
            ])
            permissionModes[id] = mode
        }
        onEvent?(.threadInvalidated(sessionID: id))
    }

    private func setOption(_ option: String, to value: String, of id: String, in session: Session) async throws {
        let reply = try await connection.request("session/set_config_option", ["sessionId": id, "configId": option, "value": value])
        apply(reply["configOptions"], to: session)
    }

    func contextWindow(for thread: AgentThread) async -> Int? {
        if let window = sessions[thread.sessionID]?.contextUsage?.window { return window }
        return (sessions[thread.sessionID]?.model ?? thread.model ?? defaultSettings?.model).flatMap { contextWindows[$0] }
    }

    func skills(in directory: String) async throws -> [AgentSkill] { commands }

    func setEnabled(_ isEnabled: Bool) {
        self.isEnabled = isEnabled
        guard !isEnabled else { return }
        for task in opening.values { task.cancel() }
        connection.stop()
    }

    // MARK: - Server

    private func start() async throws {
        guard isEnabled else { throw IntegrationError(message: "\(provider.name) is turned off.") }
        try await connection.start()
    }

    /// Whether stopping the server would end nothing: no turn, question or side chat.
    private var isUnused: Bool {
        opening.isEmpty && decisions.isEmpty && textOutputs.isEmpty && sideChats.isEmpty
            && !sessions.values.contains(where: \.isWorking)
    }

    /// Every open session and pending decision went with the server. One
    /// that rests had nothing under way, so its chats show as they did.
    private func closed() {
        toolCalls.removeAll()
        if connection.restingSince != nil {
            for session in sessions.values { session.isResting = true }
            return
        }
        let ids = Array(sessions.keys)
        sessions.removeAll()
        for id in decisions.keys { onEvent?(.interactionResolved(id: id)) }
        decisions.removeAll()
        for id in ids {
            onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(status: .unknown)))
        }
    }

    private func receive(_ method: String, _ params: [String: Any]) {
        if method == "_x.ai/models/update" {
            receiveModels(params)
            if let current = params["currentModelId"] as? String {
                defaultSettings = TaskStartSettings(model: current, isFastMode: false)
            }
            return
        }
        guard method == "session/update", let id = params["sessionId"] as? String,
              let raw = params["update"] as? [String: Any] else { return }
        let update = Self.normalized(raw)
        let kind = update["sessionUpdate"] as? String
        if let output = textOutputs[id] {
            if kind == "agent_message_chunk", let chunk = (update["content"] as? [String: Any])?["text"] as? String,
               output.utf8.count + chunk.utf8.count <= AgentTextRequest.maxOutputBytes {
                textOutputs[id] = output + chunk
            } else if kind == "tool_call" || kind == "tool_call_update" || kind == "agent_message_chunk" {
                textOutputs[id] = nil
                connection.notify("session/cancel", ["sessionId": id])
            }
            return
        }
        if kind == "available_commands_update" {
            let parsed = (update["availableCommands"] as? [[String: Any]] ?? []).compactMap { command -> AgentSkill? in
                guard let name = command["name"] as? String, !name.isEmpty else { return nil }
                return AgentSkill(name: name, description: command["description"] as? String ?? "")
            }
            if !parsed.isEmpty { commands = parsed }
            return
        }
        guard let session = sessions[id] else { return }
        switch kind {
        case "session_info_update":
            guard let title = update["title"] as? String, !title.isEmpty else { return }
            if let pending = session.pendingTitle {
                session.pendingTitle = nil
                if pending != title {
                    Task { try? await name(id, pending) }
                    return
                }
            }
            session.title = title
            listedThreads[id]?.title = title
            listedThreads[id]?.hasProviderTitle = true
            if sideChats[id] == nil { onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(title: title))) }
        case "config_option_update":
            apply(update["configOptions"], to: session)
            onEvent?(.threadInvalidated(sessionID: id))
        default:
            // A replayed call that never finished isn't one under way.
            if !session.isLoading { trackToolCall(update, of: id) }
            if session.conversation.apply(update), !session.isLoading { onEvent?(.transcriptChanged(sessionID: id)) }
        }
    }

    /// Keeps which session makes each call of Diffs’ tools while it's under way.
    private func trackToolCall(_ update: [String: Any], of sessionID: String) {
        guard let callID = update["toolCallId"] as? String else { return }
        switch update["status"] as? String {
        case "completed", "failed", "cancelled":
            toolCalls[callID] = nil
        default:
            if update["sessionUpdate"] as? String == "tool_call", (update["name"] as? String)?.hasPrefix("mcp__\(ToolServer.name)__") == true {
                toolCalls[callID] = sessionID
            }
        }
    }

    /// A tool call as the shared transcript reads one: Grok names the tool and
    /// its kind in `_meta`, and calls an MCP tool through `use_tool`, which
    /// names it `server__tool`.
    private static func normalized(_ update: [String: Any]) -> [String: Any] {
        guard ["tool_call", "tool_call_update"].contains(update["sessionUpdate"] as? String),
              let tool = (update["_meta"] as? [String: Any])?["x.ai/tool"] as? [String: Any] else { return update }
        var update = update
        if update["kind"] == nil, let kind = tool["kind"] as? String {
            update["kind"] = kind == "write" ? "edit" : kind
        }
        if let name = tool["name"] as? String {
            let input = update["rawInput"] as? [String: Any]
            if name == "use_tool", let inner = input?["tool_name"] as? String {
                update["name"] = "mcp__\(inner)"
                update["rawInput"] = input?["tool_input"]
            } else {
                update["name"] = name
            }
        }
        return update
    }

    private func receive(_ request: ACPRequest) {
        guard let sessionID = request.params["sessionId"] as? String, textOutputs[sessionID] == nil,
              let session = sessions[sessionID] else {
            return connection.refuse(request)
        }
        let id = "\(provider.rawValue):\(UUID().uuidString)"
        guard let (decision, interaction) = ACPDecision.decision(
            for: request.method, params: request.params, id: id, taskID: "\(provider.rawValue):\(sessionID)", agent: provider.name) else {
            return connection.refuse(request)
        }
        // Full Access allows tools without asking; questions still go to the user.
        if case .permission = decision, permissionModes[sessionID] == .fullAccess {
            return connection.respond(to: request, with: decision.result(for: AgentDecision(allowed: true)))
        }
        decisions[id] = Pending(request: request, decision: decision, sessionID: sessionID)
        onEvent?(.interactionRequested(interaction))
        update(session, id: sessionID, status: .waiting)
    }

    /// Withdraws what the session asked, as cancelling its turn does.
    private func withdrawDecisions(of sessionID: String) {
        for (id, pending) in decisions where pending.sessionID == sessionID {
            decisions[id] = nil
            connection.respond(to: pending.request, with: pending.decision.cancellation)
            onEvent?(.interactionResolved(id: id))
        }
    }

    private func update(_ session: Session, id: String, status: AgentThreadStatus) {
        guard session.status != status else { return }
        if status == .done, session.status.isWorking {
            session.conversation.finish()
            onEvent?(.transcriptChanged(sessionID: id))
        }
        let startsTurn = status == .processing && !session.status.isWorking
        session.status = status
        onEvent?(.threadUpdated(sessionID: id, update: AgentThreadUpdate(status: status, updatedAt: .now, startsNewTurn: startsTurn)))
    }
}
