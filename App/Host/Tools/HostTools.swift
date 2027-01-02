import Foundation

/// The tools the host offers agents: handing work to sessions and following
/// it for both the agents this Mac runs and paired ones such as ChatGPT;
/// asking the user for a secret and showing a page only for the agents this
/// Mac runs, in their own chat.
///
/// Every change goes through the host's request handling as the caller's
/// device, the same way a client's would, so the orchestrator links what an
/// agent starts and prompts to its session and reports results back to it.
@MainActor
struct HostTools {
    typealias Tool = ToolServer.Tool
    typealias ToolCall = ToolServer.ToolCall
    typealias Failure = ToolServer.Failure

    let integrations: AgentIntegrationStore
    let secrets: SecretRequests
    let mediaHosting: any MediaHosting
    let snapshot: () -> WireTasksSnapshot
    /// The mode new chats start in, as Settings sets it.
    let defaultMode: () -> PermissionMode
    /// Performs a request as the device that called a tool, for the session it calls from.
    let perform: (HostRequest, Actor) async -> HostReply
    /// Reloads a task's conversation for the clients following it.
    let refreshTranscript: (String) -> Void

    /// The longest a paired agent waits on a session in one call.
    private static let maximumWait = BrowserTools.longestWait
    private static let maximumTurns = 20

    /// Each tool says how to use it, and only what its name and schema don't;
    /// failures explain themselves. Agents get no other instructions about them.
    var tools: [Tool] {
        let orchestrating: (IntegrationSettings) -> Bool = { $0.isOrchestratorEnabled }
        let session = ToolSchema.string("ID, or a prefix only it has.")
        let project = ToolSchema.string("ID, name or folder name.")
        return [
            Tool(
                name: "list_projects",
                description: "Lists the projects sessions start in, and the agents and models that can run them.",
                properties: [:], audience: [.localAgents, .paired], isEnabled: orchestrating, readsOnly: true, run: listProjects
            ),
            Tool(
                name: "list_sessions",
                description: "Lists sessions newest first, with what each waits on.",
                properties: [
                    "project": project,
                    "status": ["type": "array", "items": ToolSchema.choice(AgentThreadStatus.allCases.map(\.toolName))],
                    "include_settled": ToolSchema.boolean(),
                    "limit": ToolSchema.integer("Default 30."),
                ],
                audience: [.localAgents, .paired], isEnabled: orchestrating, readsOnly: true, run: listSessions
            ),
            Tool(
                name: "read_session",
                description: "Reads a session's status, the questions and approvals it waits on, and its latest turns.",
                properties: [
                    "session": session,
                    "turns": ToolSchema.integer("Default 1."),
                    "after": ToolSchema.string("A message ID: return the messages after it instead of turns."),
                    "wait_seconds": ToolSchema.integer(
                        "Only for agents outside this Mac, such as ChatGPT: wait up to this long (at most \(Self.maximumWait)) for the turn to end or "
                            + "need an answer. Agents on this Mac end their turn instead, and Diffs sends them the result."),
                ],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, readsOnly: true, run: readSession
            ),
            Tool(
                name: "start_session",
                description: """
                    Starts a session in a project; its agent sees only your prompt, so make it self-contained. Hand work \
                    to other providers' agents only this way, not through their CLIs: when it helps, to a few sessions \
                    at most, and never work handed to you. An agent on this Mac then ends its turn: Diffs sends it the \
                    session's questions as they come (answer with respond) and, once all its sessions are done, their \
                    results in one message; others follow it with read_session. To consult several models, give sessions on different providers and \
                    models the same brief, asking for an approach without editing files, then combine the best ideas and say whose they were.
                    """,
                properties: [
                    "project": project,
                    "prompt": ToolSchema.string(),
                    "provider": ToolSchema.choice(AgentProviderDefinition.all.map(\.info.id.rawValue), "Defaults to yours, else the first available."),
                    "model": ToolSchema.string(),
                    "effort": ToolSchema.string(),
                    "standalone": ToolSchema.boolean("A top-level session reporting to no one, never nested or your subagent. Only when the user asks for an independent or standalone agent."),
                ],
                required: ["project", "prompt"], audience: [.localAgents, .paired], isEnabled: orchestrating, alwaysLoads: true, run: startSession
            ),
            Tool(
                name: "send_prompt",
                description: """
                    Sends a prompt to a session. While it works, the prompt waits for the turn to end. An agent on this \
                    Mac then ends its turn, as with start_session.
                    """,
                properties: [
                    "session": session,
                    "prompt": ToolSchema.string(),
                    "steer": ToolSchema.boolean("Join the turn under way instead; it arrives once the running tool call finishes."),
                ],
                required: ["session", "prompt"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: sendPrompt
            ),
            Tool(
                name: "respond",
                description: "Answers the questions, or allows or declines the tool run, a session waits on.",
                properties: [
                    "session": session,
                    "interaction": ToolSchema.string("Optional when only one waits."),
                    "allow": ToolSchema.boolean("False declines. Default true."),
                    "answers": ["type": "object", "additionalProperties": ["type": "array", "items": ["type": "string"]],
                                "description": "By question ID: options, or your own text."],
                ],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: respond
            ),
            Tool(
                name: "stop_session",
                description: "Stops a session's turn and every session working for it. Nothing reports back from what's stopped.",
                properties: ["session": session],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: stopSession
            ),
            Tool(
                name: "update_session",
                description: """
                    Changes only what you give. Settling moves a session out of the active list and stops its agent; \
                    your own settles once your turn ends. Model, effort and fast mode apply from its next turn.
                    """,
                properties: [
                    "session": session,
                    "title": ToolSchema.string(),
                    "settled": ToolSchema.boolean(),
                    "snooze_until": ToolSchema.string("Future ISO 8601 time or 'indefinite'. An empty string unsnoozes."),
                    "unread": ToolSchema.boolean(),
                    "model": ToolSchema.string(),
                    "effort": ToolSchema.string(),
                    "fast": ToolSchema.boolean(),
                    "permission_mode": ToolSchema.choice(
                        PermissionMode.allCases.map(\.rawValue), "Capped at yours. A mode it started without restarts it once its turn ends."),
                    "take_queued_prompt": ToolSchema.boolean("Removes the prompt you queued for it and returns its text."),
                ],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: updateSession
            ),
            Tool(
                name: "fork_session",
                description: """
                    Copies a session's conversation into a new session that waits for a prompt. A side chat instead \
                    answers questions about the conversation without changing it, replacing the session's previous one.
                    """,
                properties: [
                    "session": session,
                    "provider": ToolSchema.choice(
                        AgentProviderDefinition.all.map(\.info.id.rawValue), "Another provider takes over the conversation so far. Defaults to the session's."),
                    "before": ToolSchema.string("A prompt's message ID: copy only the conversation before it."),
                    "side_chat": ToolSchema.boolean(),
                ],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: forkSession
            ),
            Tool(
                name: "delete_session",
                description: "Deletes a session and its conversation for good. Only when the user asks.",
                properties: ["session": session],
                required: ["session"], audience: [.localAgents, .paired], isEnabled: orchestrating, run: deleteSession
            ),
            Tool(
                name: "request_secret",
                description: """
                    Asks the user for secrets, such as API keys or passwords, in a private question, as soon as one is \
                    needed; never ask in chat. Returns owner-only files, deleted after a day: read one only inside the \
                    command that uses it, as in `--token "$(cat <file>)"`, and never print, log or copy it.
                    """,
                properties: [
                    "label": ToolSchema.string("Such as \"Stripe test secret key\"."),
                    "reason": ToolSchema.string("What it's for and where the user finds it."),
                    "url": ToolSchema.string("Its sign-in or setup page."),
                    "fields": [
                        "type": "array", "minItems": 1, "maxItems": 8,
                        "description": "Values that go together, such as an email and password, each saved to its own file.",
                        "items": [
                            "type": "object", "required": ["name", "label"], "additionalProperties": false,
                            "properties": [
                                "name": ToolSchema.string("Its key in files: a letter, then letters, digits or _, up to 32."),
                                "label": ToolSchema.string(),
                                "secret": ToolSchema.boolean("False shows typing, as for an email. Default true."),
                            ],
                        ],
                    ],
                    "value": ToolSchema.string("A secret the user already pasted in chat: saved to a file without asking."),
                    "timeout_seconds": ToolSchema.integer(
                        "1 to \(SecretRequests.longestWait.components.seconds), default \(SecretRequests.defaultWait.components.seconds)."),
                    "client_request_id": ToolSchema.string("Repeating a call with it returns the first call's answer."),
                ],
                required: ["label", "reason"], audience: .localAgents, isEnabled: { $0.isSecretRequestsEnabled }, alwaysLoads: true,
                run: requestSecret
            ),
            Tool(
                name: "preview_page",
                description: """
                    Check a self-contained HTML diagram privately before show_page. Returns a screenshot, content height \
                    and horizontal overflow. Check both desktop (728px) and phone (360px). Inline CSS, scripts and \
                    images for preview. Local files and network resources are unavailable here. See show_page for layout.
                    """,
                properties: [
                    "file": ToolSchema.string("Absolute path to the HTML document."),
                    "width": ToolSchema.integer("CSS pixels, 240 to 1600. Default 728."),
                    "appearance": ToolSchema.choice(["light", "dark"]),
                ],
                required: ["file"], audience: .localAgents, isEnabled: { $0.isVisualizationsEnabled },
                alwaysLoads: true, reply: previewPage
            ),
            Tool(
                name: ChatPages.toolName,
                description: """
                    Show a finished HTML chart, diagram or mockup inline above your final reply. Use a chart for trends \
                    or comparisons and show requested visuals here. Check with preview_page first, fix clipping, overlaps \
                    and unreadable labels at both widths, then show the final file once. Don't announce or repeat it. \
                    Never start a server or open a browser for this. Inline styles and scripts. The published page can \
                    also load images by absolute path or relative to the task folder.

                    The frame follows the reply width (about 728px on desktop, 320–390px on phones) and fits content up \
                    to 20,000px tall. Use fluid widths. Reflow diagrams at narrow widths, stacking nodes and rerouting \
                    connectors as needed so labels stay readable. Wrap wide tables in an overflow-x:auto container. Give \
                    charts fixed pixel heights. Let content determine page height. Avoid vh and 100% html/body heights.
                    Leave html, body and the outer element transparent with no outer card, border, banner title or side \
                    padding. An overridable 8px gutter protects shadows and focus rings. Give individual boxes that \
                    need backgrounds 16px padding and var(--radius) corners.

                    The base sheet sets text and font. Use theme CSS variables for light and dark mode instead of fixed \
                    colors: --background, --foreground, --muted, --card, --popover, --secondary, --border, --ring, \
                    --primary, --accent, --destructive, --warning, --success, --info, --code-background (most have a \
                    matching -foreground, accent, destructive and warning also have -surface), --chart-1 to --chart-6, \
                    --radius, --font-sans, --font-mono.
                    """,
                properties: [
                    "title": ToolSchema.string(),
                    "file": ToolSchema.string("Absolute path."),
                ],
                required: ["title", "file"], audience: .localAgents, isEnabled: { $0.isVisualizationsEnabled }, alwaysLoads: true, run: showPage
            ),
            Tool(
                name: "show_media",
                description: """
                    Shows a PDF, audio or video file, such as a screen recording, in your reply on every device: put the \
                    Markdown it returns in your reply. Diffs keeps its own copy, deleted after a week. It streams to \
                    phones, so keep videos small: 720p H.264 or HEVC MP4, short.
                    """,
                properties: [
                    "file": ToolSchema.string("Absolute path."),
                    "caption": ToolSchema.string(),
                ],
                required: ["file"], audience: .localAgents, run: showMedia
            ),
        ]
    }

    // MARK: - Reading

    private func listProjects(_ call: ToolCall) throws -> String {
        let snapshot = snapshot()
        return try json(ProjectsResult(projects: snapshot.workspaces.map(ProjectJSON.init), agents: snapshot.providers.map(AgentJSON.init)))
    }

    private func listSessions(_ call: ToolCall) throws -> String {
        let snapshot = snapshot()
        let workspace = try call.string("project").map { try project($0, in: snapshot) }
        let statuses = Set((call.arguments["status"] as? [String]) ?? [])
        let includeSettled = call.bool("include_settled") ?? false
        let tasks = snapshot.tasks
            .filter { !$0.isSideChat && (includeSettled || !$0.isSettled) }
            .filter { workspace == nil || $0.workspaceID == workspace?.id }
            .filter { statuses.isEmpty || statuses.contains($0.status.toolName) }
            .sorted(by: WireTask.newestFirst)
            .prefix(max(1, call.int("limit") ?? 30))
        return try json(["sessions": tasks.map { session($0, in: snapshot) }])
    }

    private func readSession(_ call: ToolCall) async throws -> String {
        var task = try session(try call.required("session"))
        if let seconds = call.int("wait_seconds"), seconds > 0 {
            if call.isLocal, call.caller != nil {
                throw Failure("Don't wait on a session you handed work to: end your turn, and Diffs sends you its result as a new message.")
            }
            task = await waitForTurn(task.id, seconds: min(seconds, Self.maximumWait)) ?? task
        }
        guard let thread = integrations.threads.first(where: { $0.id == task.id }) else { throw Failure("That session no longer exists.") }
        let turns = min(max(1, call.int("turns") ?? 1), Self.maximumTurns)
        let messages = try await integrations.recentMessages(for: thread, turns: turns, through: call.string("after")).foldingReports()
        let shown: [TranscriptMessage]
        if let after = call.string("after") {
            guard let index = messages.firstIndex(where: { $0.id == after }) else {
                throw Failure("The conversation has no message with the ID “\(after)”.")
            }
            shown = Array(messages[(index + 1)...])
        } else {
            let starts = messages.indices.filter { messages[$0].startsTurn }
            shown = starts.count > turns ? Array(messages[starts[starts.count - turns]...]) : messages
        }
        return try json(ReadResult(session: session(task, in: snapshot()), messages: shown.map(MessageJSON.init)))
    }

    /// Waits until a session's turn ends or needs an answer, giving a prompt
    /// that hasn't started its turn yet a moment to.
    private func waitForTurn(_ id: String, seconds: Int) async -> WireTask? {
        let deadline = ContinuousClock.now + .seconds(seconds)
        let start = ContinuousClock.now
        while ContinuousClock.now < deadline, !Task.isCancelled {
            guard let task = snapshot().tasks.first(where: { $0.id == id }) else { return nil }
            let isPending = task.queuedPrompt?.isPending == true || task.status == .processing
            let mightStart = ContinuousClock.now - start < .seconds(3) && task.status != .waiting
            if !isPending && !mightStart { return task }
            try? await Task.sleep(for: .seconds(1))
        }
        return snapshot().tasks.first { $0.id == id }
    }

    // MARK: - Handing work over

    private func startSession(_ call: ToolCall) async throws -> String {
        let snapshot = snapshot()
        let workspace = try project(try call.required("project"), in: snapshot)
        let prompt = try call.required("prompt")
        let standalone = call.bool("standalone") ?? false
        let model = call.string("model"), effort = call.string("effort")
        // A named provider wins. Otherwise the caller's own (its ID starts with it),
        // unless only another offers the named model; failing both, the first available.
        let own = call.caller.map { id in AgentProvider(rawValue: String(id.prefix { $0 != ":" })) }
        let candidates = snapshot.providers.filter { $0.isAvailable && $0.provider == own }
            + snapshot.providers.filter { $0.isAvailable && $0.provider != own }
        let offering = candidates.first { $0.models?.model(running: model) != nil }
        let provider = try call.string("provider").map { name in
            let provider = AgentProvider(rawValue: name)
            guard provider.definition != nil else { throw Failure("Unknown provider “\(name)”.") }
            return provider
        } ?? (offering ?? candidates.first)?.provider
        guard let provider else { throw Failure("No agent is turned on on this Mac.") }
        let actor = try actingAs(call, linksCaller: !standalone)
        // Delegating never widens what the caller may do.
        let mode = defaultMode().capped(at: try ceiling(of: call))
        let settings = TaskStartSettings(model: model, reasoningEffort: effort, permissionMode: mode)
        let reply = await perform(.compose(provider: provider, workspaceID: workspace.id, settings: settings, standalone: standalone ? true : nil), actor)
        guard case .task(let id) = reply else { throw failure(reply) }
        let sent = await perform(.prompt(taskID: id, text: prompt, images: []), actor)
        if case .failed(let message) = sent { throw Failure("The session \(id) started. Prompt delivery was not confirmed. \(message)") }
        return try json(["session": currentSession(id)])
    }

    private func sendPrompt(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        let ceiling = try checkMode(of: task, for: call)
        let prompt = try call.required("prompt")
        var actor = try actingAs(call)
        actor.promptCeiling = ceiling
        let steer = call.bool("steer") ?? false
        let reply = await perform(.prompt(taskID: task.id, text: prompt, images: [], queue: steer ? nil : UUID()), actor)
        if case .failed = reply { throw failure(reply) }
        let current = snapshot().tasks.first { $0.id == task.id }
        return try json(Delivered(session: current.map { session($0, in: snapshot()) }, queued: current?.queuedPrompt?.isPending == true && !steer))
    }

    private func respond(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        let interaction = try interaction(call.string("interaction"), in: task)
        guard interaction.supportsResponse, !SecretRequests.isRequest(interaction.id) else {
            throw Failure("Only the user can answer “\(interaction.title)”, on the Mac. Ask them to.")
        }
        let allow = call.bool("allow") ?? true
        try checkMode(of: task, for: call)
        if allow, interaction.questions.isEmpty, try ceiling(of: call) != .fullAccess {
            throw Failure("Only a caller with full access can allow “\(interaction.title)”. Decline it, or ask the user to answer it.")
        }
        var answers: [String: [String]] = [:]
        for (key, value) in call.arguments["answers"] as? [String: Any] ?? [:] {
            answers[key] = (value as? [String]) ?? (value as? String).map { [$0] } ?? []
        }
        if allow {
            for question in interaction.questions {
                let given = answers[question.id] ?? []
                if given.isEmpty { throw Failure("“\(question.title)” (\(question.id)) needs an answer.") }
                if given.count > 1 && !question.allowsMultiple { throw Failure("“\(question.title)” takes one answer.") }
            }
        }
        let decision = AgentDecision(allowed: allow, answers: allow ? answers : [:])
        let reply = await perform(.task(id: task.id, action: .respond(interactionID: interaction.id, decision: decision)), try actingAs(call))
        if case .failed = reply { throw failure(reply) }
        return try json(["session": currentSession(task.id)])
    }

    private func stopSession(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        let reply = await perform(.interrupt(taskID: task.id), try actingAs(call))
        if case .failed = reply { throw failure(reply) }
        return try json(["session": currentSession(task.id)])
    }

    // MARK: - Managing sessions

    private func updateSession(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        let actor = managingAs(call)
        // Settings first, as the model decides the fast mode and permission
        // modes it takes, and settling last, as it stops the agent.
        var changes: [(field: String, action: TaskAction, allowedBy: TaskActions?)] = []
        let model = call.string("model"), effort = call.string("effort")
        if model != nil || effort != nil {
            let models = snapshot().providers.first { $0.provider == task.provider }?.models ?? []
            let current = models.model(running: task.model)?.id ?? task.model
            guard let id = model.map({ models.model(running: $0)?.id ?? $0 }) ?? current else {
                throw Failure("Give model too: Diffs doesn't know which model this session runs.")
            }
            changes.append(("model", .selectModel(id: id, reasoningEffort: effort ?? (id == current ? task.reasoningEffort : nil)), nil))
        }
        if let fast = call.bool("fast") { changes.append(("fast", .setFastMode(fast), nil)) }
        if let name = call.string("permission_mode") {
            guard let mode = PermissionMode(rawValue: name) else { throw Failure("Unknown permission mode “\(name)”.") }
            changes.append(("permission_mode", .setPermissionMode(mode.capped(at: try ceiling(of: call))), nil))
        }
        if let title = call.string("title") { changes.append(("title", .rename(title: title), .rename)) }
        if let unread = call.bool("unread"), unread != task.hasUnreadResult {
            changes.append(("unread", unread ? .markUnread : .markRead, unread ? .markUnread : .markRead))
        }
        if call.arguments["snooze_until"] != nil {
            if let text = call.string("snooze_until") {
                let date = text == "indefinite" ? Date.distantFuture : try? Date(text, strategy: .iso8601)
                guard let date, date > .now else {
                    throw Failure("snooze_until takes a future ISO 8601 time or 'indefinite'.")
                }
                changes.append(("snooze_until", .snooze(until: date), .snooze))
            } else if task.isSnoozed {
                changes.append(("snooze_until", .unsnooze, .unsnooze))
            }
        }
        if call.bool("take_queued_prompt") == true { changes.append(("take_queued_prompt", .takeQueuedPrompt, nil)) }
        if let settled = call.bool("settled"), settled != task.isSettled {
            changes.append(("settled", settled ? .settle : .restore, settled ? .settle : .restore))
        }
        // Organizing a session that can't take it now would do nothing, so it's refused up front.
        if let refused = changes.first(where: { $0.allowedBy.map { !task.actions.contains($0) } ?? false }) {
            throw Failure("Diffs can't change \(refused.field) for this session right now.")
        }
        var result = Updated()
        var changed: [String] = []
        for change in changes {
            let reply = await perform(.task(id: task.id, action: change.action), actor)
            switch reply {
            case .failed(let message):
                throw Failure(changed.isEmpty ? message : "\(message) It did change \(changed.joined(separator: ", ")).")
            case .queuedPrompt(let text, _): result.takenPrompt = text
            default: break
            }
            changed.append(change.field)
        }
        if call.bool("settled") == true, !task.isSettled, task.id == call.caller { result.settlesWhenTurnEnds = true }
        result.session = currentSession(task.id)
        return try json(result)
    }

    private func forkSession(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        // A fork runs as its session does, so it never widens what the caller may hand work to.
        try checkMode(of: task, for: call)
        let actor = managingAs(call)
        if call.bool("side_chat") == true {
            guard task.actions.contains(.sideChat) else { throw Failure("This session can't start a side chat right now.") }
            let reply = await perform(.task(id: task.id, action: .startSideChat), actor)
            guard case .task(let id) = reply else { throw failure(reply) }
            return try json(["session": currentSession(id)])
        }
        guard task.actions.contains(.fork) else { throw Failure("This session can't be forked right now.") }
        let provider = try call.string("provider").map { name in
            let provider = AgentProvider(rawValue: name)
            guard provider.definition != nil else { throw Failure("Unknown provider “\(name)”.") }
            return provider
        } ?? task.provider
        // Forks start before a prompt's edit target, which isn't always its message ID.
        var target: String?
        if let before = call.string("before") {
            guard let thread = integrations.threads.first(where: { $0.id == task.id }) else { throw Failure("That session no longer exists.") }
            guard let message = try await integrations.recentMessages(for: thread, through: before).first(where: { $0.id == before }) else {
                throw Failure("The conversation has no message with the ID “\(before)”.")
            }
            guard let editTarget = message.editTarget else { throw Failure("before takes the ID of one of its prompts.") }
            target = editTarget
        }
        let reply = await perform(.task(id: task.id, action: .fork(into: provider, before: target)), actor)
        guard case .forked(let id, _) = reply else { throw failure(reply) }
        return try json(["session": currentSession(id)])
    }

    private func deleteSession(_ call: ToolCall) async throws -> String {
        let task = try session(try call.required("session"))
        guard task.id != call.caller else { throw Failure("A session can't delete itself; ask the user to.") }
        guard task.actions.contains(.delete) else { throw Failure("Diffs can't delete this session now.") }
        let reply = await perform(.task(id: task.id, action: .delete), managingAs(call))
        if case .failed = reply { throw failure(reply) }
        return try json(["deleted": task.id])
    }

    // MARK: - The caller's own chat

    private func requestSecret(_ call: ToolCall) async throws -> String {
        let caller = try call.requiredCaller()
        let label = try call.required("label"), reason = try call.required("reason")
        let link = try call.string("url").map { text in
            guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else {
                throw Failure("url takes an http or https address.")
            }
            return url
        }
        if let value = call.arguments["value"] as? String, !value.isEmpty {
            guard call.arguments["fields"] == nil else { throw Failure("A pasted value is one secret; leave out fields.") }
            return try json(["status": "saved", "file": try secrets.savePasted(value)])
        }
        let fields = try secretFields(call.arguments["fields"])
        let wait = call.int("timeout_seconds").map { min(max(.seconds($0), .seconds(1)), SecretRequests.longestWait) }
        let answer = try await secrets.request(
            label: label, reason: reason, link: link, fields: fields, wait: wait ?? SecretRequests.defaultWait,
            retryKey: call.string("client_request_id"), forTask: caller
        )
        switch answer {
        case .saved(let files):
            return fields.isEmpty
                ? try json(["status": "saved", "file": files[SecretRequests.singleField] ?? ""])
                : try json(SavedFiles(files: files))
        case .declined:
            return try json(["status": "declined", "note": "The user declined. Don't ask for it in chat or another way; say what's blocked and go on without it."])
        case .cancelled:
            return try json(["status": "cancelled", "note": "The question closed with your turn. Ask again with a new client_request_id only if it's still needed."])
        case .timedOut:
            return try json(["status": "timed_out", "note": "No answer in time. Don't ask in chat; ask again with a new client_request_id only if it's still needed."])
        }
    }

    /// The values a request asks for in one question, checked as the schema describes them.
    private func secretFields(_ value: Any?) throws -> [SecretRequests.Field] {
        guard let value else { return [] }
        guard let rows = value as? [[String: Any]], (1...8).contains(rows.count) else { throw Failure("fields takes 1 to 8 fields.") }
        let fields = try rows.map { row in
            guard let name = row["name"] as? String, name.wholeMatch(of: /[A-Za-z][A-Za-z0-9_]{0,31}/) != nil else {
                throw Failure("A field's name is a letter, then letters, digits or _, up to 32.")
            }
            guard let label = (row["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else {
                throw Failure("Give each field a label.")
            }
            return SecretRequests.Field(name: name, label: label, isSecret: row["secret"] as? Bool ?? true)
        }
        guard Set(fields.map(\.name)).count == fields.count else { throw Failure("Field names must be unique.") }
        return fields
    }

    /// The page shows from the call in the chat's history, which Diffs reads
    /// as it does the rest of the reply; this checks the file is one it can show.
    private func pageFile(_ call: ToolCall) throws -> URL {
        let path = try call.required("file")
        // The chat shows any file it can read, so the call fails only for one it can't.
        guard path.hasPrefix("/") else { throw Failure("Give the page's absolute path.") }
        let url = URL(filePath: path).resolvingSymlinksInPath()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize else {
            throw Failure("There's no file at \(path).")
        }
        guard size <= ChatPages.maximumFileSize else {
            throw Failure("The page is too large; keep it under \(ChatPages.maximumFileSize / 1024 / 1024) MB.")
        }
        return url
    }

    private func previewPage(_ call: ToolCall) async throws -> ToolServer.Reply {
        let width = call.int("width") ?? 728
        guard (240...1600).contains(width) else { throw Failure("Use a width from 240 to 1600.") }
        return try await ChatPagePreview.render(pageFile(call), width: width, appearance: call.string("appearance"))
    }

    private func showPage(_ call: ToolCall) throws -> String {
        let title = try call.required("title")
        _ = try pageFile(call)
        if let caller = call.caller { refreshTranscript(caller) }
        return "Shown in the chat as “\(title)”."
    }

    /// The copy plays from wherever the hosting keeps it; the chat shows it
    /// once the agent's reply has the Markdown.
    private func showMedia(_ call: ToolCall) async throws -> String {
        let path = try call.required("file")
        guard path.hasPrefix("/") else { throw Failure("Give the file's absolute path.") }
        guard FileManager.default.fileExists(atPath: path) else { throw Failure("There's no file at \(path).") }
        let url = URL(filePath: path)
        let playback = MediaPlayback(path: path)
        var pdf: PDFMetadata?
        if MediaSource.isPDF(path) {
            guard let metadata = await TranscriptImage.pdfMetadata(at: url) else {
                throw Failure("Choose a readable PDF without a password.")
            }
            pdf = metadata
        } else if playback == nil {
            let formats = (MediaPlayback.videoExtensions.sorted() + MediaPlayback.audioExtensions.sorted()).joined(separator: ", ")
            throw Failure("Diffs can show PDFs and these audio and video formats: \(formats).")
        }
        let source: String
        do { source = try await mediaHosting.publish(url) }
        catch { throw Failure("Diffs couldn't keep a copy of it: \(error.localizedDescription)") }
        // A video's size lets the chat leave it room before its poster loads.
        let size = playback == .video ? await TranscriptImage.size(ofVideoAt: url) : nil
        return MediaSource.markdownImage(path: source, alt: call.string("caption") ?? "", size: size, pdf: pdf)
    }

    // MARK: - Helpers

    /// Who a tool's requests act as: the caller's device, and for an agent on
    /// the Mac, the session that what it starts and prompts reports to.
    struct Actor {
        let device: ClientDevice
        let caller: String?
        var promptCeiling: PermissionMode?
    }

    private func actingAs(_ call: ToolCall, linksCaller: Bool = true) throws -> Actor {
        switch call.credential {
        case .localAgent:
            guard !linksCaller || call.caller != nil else {
                throw Failure("Diffs couldn't tell which of its chats this call comes from, so it can't report back to it.")
            }
            return Actor(device: .localAgents, caller: linksCaller ? call.caller : nil)
        case .paired(let device, _):
            return Actor(device: device, caller: nil)
        }
    }

    /// Who managing a session acts as: as `actingAs`, but an agent on the Mac
    /// Diffs can't place may still, for anything but its own session.
    private func managingAs(_ call: ToolCall) -> Actor {
        switch call.credential {
        case .localAgent: Actor(device: .localAgents, caller: call.caller)
        case .paired(let device, _): Actor(device: device, caller: nil)
        }
    }

    /// The broadest mode work the caller hands over may run in: its own
    /// session's for an agent on the Mac, what the user approved for a paired one.
    private func ceiling(of call: ToolCall) throws -> PermissionMode {
        switch call.credential {
        case .localAgent:
            return call.caller.flatMap { id in integrations.threads.first { $0.id == id }?.permissionMode } ?? defaultMode()
        case .paired(_, let access):
            guard let ceiling = access.ceiling else { throw Failure("This connection can only read sessions.") }
            return ceiling
        }
    }

    /// Refuses a session that runs with broader permissions than the caller's.
    @discardableResult
    private func checkMode(of task: WireTask, for call: ToolCall) throws -> PermissionMode {
        let ceiling = try ceiling(of: call)
        // A queued prompt can run after the permission change takes effect.
        guard ceiling.allows(task.permissionMode ?? defaultMode(), pending: task.pendingPermissionMode) else {
            throw Failure("That session has broader permissions than yours (\(ceiling.rawValue)), so you can't hand it work.")
        }
        return ceiling
    }

    /// A side chat matches only its whole ID, as fork_session returns it.
    private func session(_ selector: String) throws -> WireTask {
        let all = snapshot().tasks
        if let task = all.first(where: { $0.id == selector }) { return task }
        let tasks = all.filter { !$0.isSideChat }
        let matches = tasks.filter { $0.id.hasPrefix(selector) || $0.id.split(separator: ":", maxSplits: 1).last?.hasPrefix(selector) == true }
        // A subagent's ID extends its session's, so a prefix of the session's ID matches its subagents too.
        guard let session = matches.first(where: { parent in matches.allSatisfy { $0.id == parent.id || $0.id.hasPrefix(parent.id + ":") } }) else {
            throw Failure(matches.isEmpty
                ? "No session has the ID “\(selector)”; list_sessions lists them."
                : "Several sessions start with “\(selector)”: \(matches.map(\.id).joined(separator: ", ")). Give one of them.")
        }
        return session
    }

    private func project(_ selector: String, in snapshot: WireTasksSnapshot) throws -> WireWorkspace {
        let exact = snapshot.workspaces.filter {
            $0.id.uuidString.caseInsensitiveCompare(selector) == .orderedSame || $0.name.caseInsensitiveCompare(selector) == .orderedSame
                || $0.path == selector || $0.directory == selector
        }
        // A project's name can differ from its folder's, which agents know it by.
        let matches = !exact.isEmpty ? exact : snapshot.workspaces.filter {
            !$0.path.isEmpty && ($0.path as NSString).lastPathComponent.caseInsensitiveCompare(selector) == .orderedSame
        }
        guard matches.count == 1 else {
            let names = (matches.isEmpty ? snapshot.workspaces : matches).map { "\($0.name) (\($0.directory), ID \($0.id.uuidString))" }
                .joined(separator: "; ")
            throw Failure(matches.isEmpty
                ? "No project matches “\(selector)”. Projects: \(names)."
                : "Several projects match “\(selector)”: \(names). Give its ID.")
        }
        return matches[0]
    }

    private func interaction(_ selector: String?, in task: WireTask) throws -> AgentInteraction {
        let matches = selector.map { selector in task.interactions.filter { $0.id == selector || $0.id.hasPrefix(selector) } } ?? task.interactions
        guard matches.count == 1 else {
            throw Failure(matches.isEmpty ? "Nothing matching is waiting for an answer in this session." : "Several interactions are waiting; name one.")
        }
        return matches[0]
    }

    private func session(_ task: WireTask, in snapshot: WireTasksSnapshot) -> SessionJSON {
        SessionJSON(task, workspace: snapshot.workspaces.first { $0.id == task.workspaceID })
    }

    private func currentSession(_ id: String) -> SessionJSON? {
        let snapshot = snapshot()
        return snapshot.tasks.first { $0.id == id }.map { session($0, in: snapshot) }
    }

    private func failure(_ reply: HostReply) -> Failure {
        if case .failed(let message) = reply { return Failure(message) }
        return Failure("Diffs couldn't do that.")
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}

private nonisolated struct SavedFiles: Encodable {
    var status = "saved"
    var files: [String: String]
}

private nonisolated struct ProjectsResult: Encodable {
    var projects: [ProjectJSON]
    var agents: [AgentJSON]
}

private nonisolated struct ReadResult: Encodable {
    var session: SessionJSON
    var messages: [MessageJSON]
}

private nonisolated struct Updated: Encodable {
    var session: SessionJSON?
    var takenPrompt: String?
    var settlesWhenTurnEnds: Bool?
}

private nonisolated struct Delivered: Encodable {
    var session: SessionJSON?
    /// Waiting for the agent's turn to end.
    var queued: Bool
}
