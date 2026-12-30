import Foundation

/// A host that isn't there: it plays sample chats and projects from memory,
/// so the app can be tried before a Mac is connected. The app talks to it as
/// to any other host. Nothing it's asked to do leaves the device.
@MainActor
final class DemoHost: HostConnection {
    static let id = "demo"

    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onClose: ((String?) -> Void)?

    private var projects = DemoContent.projects()
    private var chats: [DemoChat]
    private var turns: [String: Task<Void, Never>] = [:]
    private var outputs: [UUID: WireCommandOutput] = [:]

    static func client() -> HostClient {
        // Kept while the app reconnects, as after it was in the background.
        let host = DemoHost()
        return HostClient(demoID: id, name: "Demo Mac", icon: .macStudio) { host }
    }

    init() {
        chats = DemoContent.chats(in: projects)
        for project in projects {
            for command in project.commands where command.isRunning {
                outputs[command.id] = WireCommandOutput(id: UUID(), firstLine: 0, start: 0, lines: DemoContent.output(of: command))
            }
        }
        play(DemoContent.reminderTurn, in: DemoContent.reminderChatID)
    }

    func start() {
        onEvent?(.hello(HostHello(hostID: Self.id, hostName: "Demo Mac", hostIcon: .macStudio,
                                  protocolVersion: HostProtocol.version, homeDirectory: DemoProject.home)))
        onReady?()
    }

    func close() {}

    func request(_ request: HostRequest, key: UUID?) async throws -> HostReply {
        switch request {
        case .activity, .registerPush, .unsubscribe, .refreshTasks, .openedPullRequest: return .done
        case .subscribe(let topic): send(topic)
        case .followTranscript(let taskID, _): sendTranscript(taskID)
        case .skills: return .skills(DemoContent.skills)
        case .agentUsage(let provider): return .agentUsage(DemoContent.usage(of: provider))
        case .pullRequest(let url, let action):
            guard let project = projects.first(where: { !$0.pullRequestChanges.isEmpty }) else { return Self.unavailable }
            if let state = Self.state(after: action) { setPullRequest(url, to: state) }
            return .pullRequest(DemoContent.pullRequestDetails(in: project))
        case .compose(let provider, let workspaceID, let settings, _, _, let prompt):
            guard let project = projects.first(where: { $0.id == workspaceID }) else { return Self.unavailable }
            let chat = DemoChat(DemoContent.title(for: prompt), provider, in: project, settings: settings)
            chats.append(chat)
            sendTasks()
            return .task(id: chat.id)
        case .prompt(let taskID, let text, let images, _): take(text, images: images, in: taskID)
        case .interrupt(let taskID):
            turns.removeValue(forKey: taskID)?.cancel()
            update(taskID) { $0.end(stopped: true) }
        case .task(let taskID, let action): return perform(action, on: taskID)
        case .git(let workspaceID, _, let operation):
            guard let index = projects.firstIndex(where: { $0.id == workspaceID }),
                  let reply = projects[index].perform(operation) else { return Self.unavailable }
            if operation.changesStatus { send(.git(GitScope(workspaceID: workspaceID))) }
            return .git(reply)
        case .files(let workspaceID, let request):
            guard let reply = projects.first(where: { $0.id == workspaceID })?.perform(request) else { return Self.unavailable }
            return .files(reply)
        case .command(let workspaceID, let commandID, let action): return perform(action, on: commandID, in: workspaceID)
        default: return Self.unavailable
        }
        return .done
    }

    private static let unavailable = HostReply.failed(message: "This isn’t part of the demo. Connect your Mac to use it.")

    // MARK: - What it shows

    private func send(_ topic: HostTopic) {
        switch topic {
        case .tasks: sendTasks()
        case .transcript(let taskID): sendTranscript(taskID)
        case .git(let scope):
            guard let project = projects.first(where: { $0.id == scope.workspaceID }) else { return }
            onEvent?(.git(scope, repositories: [project.status]))
        case .commands(let workspaceID):
            guard let project = projects.first(where: { $0.id == workspaceID }) else { return }
            onEvent?(.commands(workspaceID: workspaceID, commands: project.commands))
        case .commandOutput(let workspaceID, let commandID):
            let output = outputs[commandID] ?? WireCommandOutput(id: UUID(), firstLine: 0, start: 0, lines: [])
            onEvent?(.commandOutput(workspaceID: workspaceID, commandID: commandID, output: output))
        case .directory(let workspaceID, let path):
            guard let project = projects.first(where: { $0.id == workspaceID }) else { return }
            onEvent?(.directory(workspaceID: workspaceID, path: path, entries: project.entries(in: path)))
        case .backgroundSessionOutput, .file, .remoteAccess, .unknown: break
        }
    }

    private func sendTasks() {
        onEvent?(.tasks(WireTasksSnapshot(tasks: chats.map(\.task), workspaces: projects.map(\.workspace), providers: DemoContent.providers)))
    }

    private func sendTranscript(_ taskID: String) {
        guard let chat = chats.first(where: { $0.id == taskID }) else { return }
        onEvent?(.transcript(taskID: taskID, messages: chat.messages))
    }

    private func update(_ taskID: String, _ change: (inout DemoChat) -> Void) {
        guard let index = chats.firstIndex(where: { $0.id == taskID }) else { return }
        let previous = chats[index]
        change(&chats[index])
        if chats[index].messages != previous.messages { sendTranscript(taskID) }
        if chats[index].task != previous.task { sendTasks() }
    }

    // MARK: - Pull requests

    /// What an action leaves a pull request as, or nil when it only reads it.
    private static func state(after action: PullRequestAction) -> PullRequest.State? {
        switch action {
        case .details: nil
        case .markReady, .reopen: .open
        case .convertToDraft: .draft
        case .merge: .merged
        case .close: .closed
        }
    }

    private func setPullRequest(_ url: URL, to state: PullRequest.State) {
        for chat in chats {
            guard let index = chat.task.pullRequests.firstIndex(where: { $0.url == url }) else { continue }
            update(chat.id) { $0.task.pullRequests[index].state = state }
        }
    }

    // MARK: - Chats

    private func take(_ text: String, images: [Data], in taskID: String) {
        let isSteer = turns[taskID] != nil
        update(taskID) { $0.ask(text, images: images, isSteer: isSteer) }
        // One sent while the agent works joins its turn.
        if !isSteer { play(DemoContent.reply, in: taskID) }
    }

    /// Plays an agent's turn in a chat, as a real one arrives.
    private func play(_ steps: [DemoStep], in taskID: String) {
        turns[taskID] = Task {
            do {
                for step in steps {
                    switch step {
                    case .think(let seconds):
                        try await Task.sleep(for: .seconds(seconds))
                    case .use(let tool, let seconds):
                        update(taskID) { $0.use(tool) }
                        try await Task.sleep(for: .seconds(seconds))
                    case .say(let text):
                        let id = UUID().uuidString
                        var shown = ""
                        for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                            shown += (shown.isEmpty ? "" : " ") + word
                            update(taskID) { $0.say(shown, id: id) }
                            try await Task.sleep(for: .milliseconds(40))
                        }
                    }
                }
                turns[taskID] = nil
                update(taskID) { $0.end() }
            } catch {
                // Stopped, which shows the turn as ended already.
            }
        }
    }

    private func perform(_ action: TaskAction, on taskID: String) -> HostReply {
        switch action {
        case .settle:
            turns.removeValue(forKey: taskID)?.cancel()
            update(taskID) { $0.end(stopped: $0.task.status == .processing); $0.task.isSettled = true }
        case .restore: update(taskID) { $0.task.isSettled = false }
        case .snooze(let date): update(taskID) { $0.task.snoozedUntil = date }
        case .unsnooze: update(taskID) { $0.task.snoozedUntil = nil }
        case .viewed, .markRead: update(taskID) { $0.task.hasUnreadResult = false }
        case .markUnread: update(taskID) { $0.task.hasUnreadResult = true }
        case .rename(let title): update(taskID) { $0.task.title = title }
        case .delete:
            turns.removeValue(forKey: taskID)?.cancel()
            chats.removeAll { $0.id == taskID || $0.task.origin?.parentID == taskID }
            sendTasks()
        case .selectModel(let id, let effort): update(taskID) { ($0.task.model, $0.task.reasoningEffort) = (id, effort) }
        case .setFastMode(let isOn): update(taskID) { $0.task.isFastMode = isOn }
        case .setPermissionMode(let mode): update(taskID) { $0.task.permissionMode = mode }
        case .respond(_, let decision):
            guard let interaction = chats.first(where: { $0.id == taskID })?.task.interactions.first else { return .done }
            update(taskID) { $0.resume() }
            play(DemoContent.turn(after: decision, on: interaction), in: taskID)
        case .fork, .startSideChat, .openTerminal, .rewind, .takeQueuedPrompt, .stopBackgroundSession: return Self.unavailable
        }
        return .done
    }

    // MARK: - Commands

    private func perform(_ action: CommandAction, on commandID: UUID, in workspaceID: UUID) -> HostReply {
        guard let project = projects.firstIndex(where: { $0.id == workspaceID }),
              let index = projects[project].commands.firstIndex(where: { $0.id == commandID }) else { return Self.unavailable }
        switch action {
        case .run(_, nil):
            let command = projects[project].commands[index]
            // The web server keeps running, as a real one does.
            projects[project].commands[index].isRunning = command.title == DemoContent.serverCommand
            projects[project].commands[index].exitCode = command.title == DemoContent.serverCommand ? nil : 0
            outputs[commandID] = WireCommandOutput(id: UUID(), firstLine: 0, start: 0, lines: DemoContent.output(of: command))
        case .stop:
            projects[project].commands[index].isRunning = false
        case .clear:
            outputs[commandID] = nil
        default: return Self.unavailable
        }
        send(.commands(workspaceID: workspaceID))
        send(.commandOutput(workspaceID: workspaceID, commandID: commandID))
        sendTasks()
        return .done
    }
}

/// Part of a scripted turn.
nonisolated enum DemoStep {
    case think(Double)
    case use(ToolActivity, Double)
    case say(String)
}

/// A sample chat: its row in the list and its conversation.
struct DemoChat {
    var task: WireTask { didSet { task.actions = Self.actions(for: task) } }
    var messages: [TranscriptMessage] = []

    var id: String { task.id }

    init(_ title: String, _ provider: AgentProvider, in project: DemoProject, id: String = UUID().uuidString, minutesAgo: Double = 0,
         status: AgentThreadStatus = .idle, settings: TaskStartSettings? = nil) {
        let defaults = DemoContent.providers.first { $0.provider == provider }?.defaultSettings
        task = WireTask(
            id: "\(provider.rawValue):demo-\(id)", title: title, provider: provider, status: status,
            projectName: project.name, path: project.path, directory: "~/\(project.name)", workspaceID: project.id,
            updatedAt: .now.addingTimeInterval(-minutesAgo * 60), hasUnreadResult: false, isSettled: false, supportsDeletion: true, actions: [],
            model: settings?.model ?? defaults?.model, reasoningEffort: settings?.reasoningEffort ?? defaults?.reasoningEffort,
            isFastMode: settings?.isFastMode ?? false, permissionMode: settings?.permissionMode ?? defaults?.permissionMode,
            contextUsage: WireContextUsage(tokens: 46_000, window: 200_000), checkout: TaskCheckout(repository: project.root))
        task.actions = Self.actions(for: task)
    }

    private static func actions(for task: WireTask) -> TaskActions {
        guard !task.isSubagent else { return [] }
        var actions: TaskActions = [.settle, .restore, .snooze, .unsnooze, .rename, .delete, .markRead, .markUnread, .attachImages]
        if task.status != .waiting { actions.formUnion([.prompt, .selectModel]) }
        if task.status.isWorking { actions.insert(.interrupt) }
        return actions
    }

    mutating func ask(_ text: String, images: [Data] = [], isSteer: Bool = false) {
        let id = UUID().uuidString
        messages.append(TranscriptMessage(id: id, role: .user, blocks: [.text(text, id: id)], images: images.isEmpty ? nil : images,
                                          isSteer: isSteer, turnStartedAt: isSteer ? nil : .now))
        task.isSettled = false
        resume()
    }

    /// The agent works, on a new turn or once it's been answered.
    mutating func resume() {
        (task.status, task.interactions, task.updatedAt) = (.processing, [], .now)
    }

    mutating func use(_ tool: ToolActivity) {
        let index = reply()
        messages[index].blocks.append(.tools(count: 1, id: UUID().uuidString))
        messages[index].lastToolKind = tool
    }

    mutating func say(_ text: String, id: String = UUID().uuidString) {
        let index = reply()
        if messages[index].blocks.last?.id == id { messages[index].blocks.removeLast() }
        messages[index].blocks.append(.text(text, id: id))
    }

    /// The turn is over. Nothing happens to a chat whose agent isn't working.
    mutating func end(stopped: Bool = false) {
        guard task.status.isWorking else { return }
        let index = reply()
        if stopped { messages[index].blocks.append(.event(.stopped, id: UUID().uuidString)) }
        messages[index].turnEndedAt = .now
        messages[index].lastToolKind = nil
        (task.status, task.interactions, task.updatedAt) = (stopped ? .stopped : .done, [], .now)
        task.hasUnreadResult = !stopped
    }

    /// The agent's message to add to, after the last prompt.
    private mutating func reply() -> Int {
        if messages.last?.role != .assistant {
            messages.append(TranscriptMessage(id: UUID().uuidString, role: .assistant, blocks: []))
        }
        return messages.count - 1
    }

    /// A turn from the past, which ended when the chat was last updated.
    mutating func add(_ prompt: String, seconds: Double, notes: [String] = [], reply: String) {
        let past = task
        ask(prompt)
        messages[messages.count - 1].turnStartedAt = past.updatedAt.addingTimeInterval(-seconds)
        for note in notes {
            say(note)
            use(.edit)
        }
        say(reply)
        messages[messages.count - 1].turnEndedAt = past.updatedAt
        messages[messages.count - 1].lastToolKind = nil
        task = past
    }
}
