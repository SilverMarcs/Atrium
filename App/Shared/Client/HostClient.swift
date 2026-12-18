import Foundation
import Observation

/// One host as a client sees it: the connection, and the state it mirrors.
///
/// Callers declare what they need with `follow(_:)`; the client subscribes
/// while anything follows a topic and resubscribes after reconnecting, so no
/// caller manages the connection itself. A host that can't be reached keeps
/// showing what was last received. Requests are async and resolve with the
/// host's reply.
///
/// Following a task's conversation only reads it. A client acknowledges a
/// task's result, or tells the host which task it shows, only when it says so
/// with `setActivity(_:)` or a request.
@MainActor
@Observable
final class HostClient: Identifiable {
    nonisolated enum State: Equatable, Sendable {
        case connecting
        case connected
        case offline(String)
    }

    let id: String
    /// Whether this is the host running in this app.
    let isLocal: Bool
    let pairedHost: PairedHost?
    private(set) var state: State = .connecting
    private(set) var hello: HostHello?
    /// The latest failed action, shown as an alert.
    var actionError: String?

    /// T3's shell already includes pending lifecycle changes.
    private(set) var tasks: WireTasksSnapshot?
    private(set) var gitStatuses: [GitScope: [GitRepositoryStatus]] = [:]
    private(set) var commands: [UUID: [WireCommand]] = [:]
    /// What followed commands printed, by command. Kept after they're no longer
    /// followed, until the host sends them again.
    private(set) var commandOutputs: [HostTopic: WireCommandOutput] = [:]
    /// Entries of followed folders, by their `.directory` topic.
    private(set) var directories: [HostTopic: [FileEntry]] = [:]
    @ObservationIgnored private var listings: [HostTopic: Task<Void, Never>] = [:]
    /// Bumped each time a followed file changes on the host, by its `.file` topic.
    private(set) var fileRevisions: [HostTopic: Int] = [:]
    /// The skills each checkout's provider can use, as the host last listed them
    /// for its composer, so the skill menu opens with them at once and
    /// prompts can tint them.
    var listedSkills: [SkillScope: [AgentSkill]] = [:]
    #if os(macOS)
    let browsers = AgentBrowsers()
    private(set) var devices: T3DeviceList?
    #endif
    let conversations = ConversationStore()
    /// Why a followed conversation couldn't be loaded, by task.
    private(set) var transcriptErrors: [String: String] = [:]
    /// New tasks opened on this device, by draft ID. One stays after its first
    /// prompt until the task list shows the task the host created for it.
    var drafts: [String: TaskDraft] = [:]

    /// Called as the transcript takes over showing a prompt sent from this
    /// device, with the message that now shows it, so a send animation still
    /// running carries on in that message's row.
    @ObservationIgnored var onPendingPromptShown: ((PendingPrompt.ID, TranscriptMessage.ID) -> Void)?
    @ObservationIgnored weak var connections: HostConnections?

    private let link: HostLink
    @ObservationIgnored private var activity = ClientActivity(isActive: false, taskID: nil)
    @ObservationIgnored private var topicCounts: [HostTopic: Int] = [:]
    /// The checkouts this device shows, by project. See `scope(for:)`.
    @ObservationIgnored var scopes: [UUID: ProjectScope] = [:]
    /// Pages and images agents showed, kept so scrolling back past one doesn't fetch it again.
    @ObservationIgnored private let media = HostMediaCache()
    @ObservationIgnored private let localName: String
    @ObservationIgnored private let localIcon: HostIcon

    /// The Mac's own host.
    init(
        localID: String,
        name: String,
        icon: HostIcon = .default,
        connection: @escaping @MainActor () -> any HostConnection
    ) {
        id = localID
        isLocal = true
        pairedHost = nil
        localName = name
        localIcon = icon
        link = HostLink(loopback: connection)
        link.client = self
    }

    init(paired host: PairedHost, pairingCode: String? = nil) {
        id = host.id
        isLocal = false
        pairedHost = host
        localName = host.hostName
        localIcon = host.hostIcon
        link = HostLink(pairingCode: pairingCode)
        link.client = self
    }

    var name: String { tasks?.hostName ?? hello?.hostName ?? localName }
    var icon: HostIcon { hello?.hostIcon ?? localIcon }
    var isConnected: Bool { state == .connected }
    var hasLiveTasks: Bool { link.hasLiveTasks }
    func start() { link.start() }
    func retryNow() { link.retryNow() }
    func stop() { link.stop() }

    func linkChanged(_ state: State) {
        self.state = state
        guard state == .connected else { return }
        if activity.isActive || activity.taskID != nil || activity.viewing != nil { send(.activity(activity)) }
        connections?.delegate?.hostDidConnect(self)
        for topic in topicCounts.keys { subscribe(topic) }
    }

    // MARK: - Activity

    /// Tells the host whether this client is in use and which of its tasks it
    /// shows, which routes alerts and counts that task as read. Clients that
    /// never call this stay out of both.
    func setActivity(_ activity: ClientActivity) {
        guard activity != self.activity else { return }
        self.activity = activity
        if isConnected { send(.activity(activity)) }
    }

    // MARK: - Topics

    /// Keeps `topic` subscribed until the calling task is cancelled. Call from `.task`.
    func follow(_ topic: HostTopic) async {
        topicCounts[topic, default: 0] += 1
        if topicCounts[topic] == 1, isConnected { subscribe(topic) }
        await Task.waitUntilCancelled()
        let remaining = (topicCounts[topic] ?? 1) - 1
        topicCounts[topic] = remaining > 0 ? remaining : nil
        guard remaining == 0 else { return }
        listings.removeValue(forKey: topic)?.cancel()
        Task {
            // A replacement view can take over the same topic during the handoff.
            guard topicCounts[topic] == nil else { return }
            if case .transcript(let id) = topic {
                transcriptErrors[id] = nil
                conversations.release(id)
            }
            if isConnected { await setSubscription(topic, active: false) }
        }
    }

    func followsTranscript(_ id: String) -> Bool {
        topicCounts[.transcript(taskID: id)] != nil
    }

    /// Subscribes again, which has the host reload what it can.
    func reload(_ topic: HostTopic) {
        if case .transcript(let taskID) = topic { transcriptErrors[taskID] = nil }
        if isConnected { subscribe(topic) }
    }

    private func subscribe(_ topic: HostTopic) {
        Task {
            guard (topicCounts[topic] ?? 0) > 0 else { return }
            await setSubscription(topic, active: true)
        }
    }

    /// UI lifetimes already belong to this client. Both runtime transports
    /// get the same subscription actions, including after a reconnect.
    private func setSubscription(_ topic: HostTopic, active: Bool) async {
        let action: T3Action
        switch topic {
        case .transcript(let id):
            action = active ? .follow(taskID: id) : .unfollow(taskID: id)
        case .git(let scope):
            action = active
                ? .followGit(workspaceID: scope.workspaceID, worktrees: scope.worktrees)
                : .unfollowGit(workspaceID: scope.workspaceID, worktrees: scope.worktrees)
        default:
            _ = try? await request(active ? HostRequest.subscribe(topic) : .unsubscribe(topic))
            return
        }
        _ = try? await request(action)
    }

    // MARK: - Requests

    func request(_ request: HostRequest) async throws -> HostReply {
        try checked(await link.connected().request(request))
    }

    /// A send or launch can retry once across a route change. Reuse the T3
    /// command ID so the server recognizes an already accepted operation.
    func request(_ action: T3Action, key: UUID? = nil) async throws -> HostReply {
        if let reply = performDraftRequest(action) { return try checked(reply) }
        func execute() async throws -> HostReply {
            try checked(await link.connected().execute(action, key: key))
        }
        guard key != nil, isConnected else { return try await execute() }
        return try await retryOnReconnect(execute)
    }

    private func checked(_ reply: HostReply) throws -> HostReply {
        switch reply {
        case .failed(let message): throw HostClientError.rejected(message)
        case .unknown: throw HostClientError.unexpectedReply
        case .git(.diff(let patch)) where patch.byteCount > HostProtocol.maxDiffBytes:
            throw HostClientError.rejected("This patch is too large to display.")
        default: return reply
        }
    }

    func send(_ request: HostRequest) {
        Task { await perform(request) }
    }

    func send(_ action: T3Action) {
        if let reply = performDraftRequest(action) {
            if case .failed(let message) = reply { actionError = message }
            return
        }
        Task { await perform(action) }
    }

    @discardableResult
    func perform(_ action: T3Action) async -> HostReply? {
        await reportingErrors { try await request(action) }
    }

    @discardableResult
    func perform(_ request: HostRequest) async -> HostReply? {
        await reportingErrors(automatic: request.isAutomatic) { try await self.request(request) }
    }

    private func reportingErrors(automatic: Bool = false, _ operation: () async throws -> HostReply) async -> HostReply? {
        do {
            return try await operation()
        } catch is CancellationError {
            return nil
        } catch HostClientError.notConnected where automatic {
            return nil
        } catch HostClientError.disconnected where automatic {
            return nil
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    // MARK: - Lookup

    func workspace(_ id: UUID?) -> WireWorkspace? {
        tasks?.workspaces.first { $0.id == id }
    }

    func task(_ id: String) -> WireTask? {
        tasks?.tasks.first { $0.id == id }
    }

    /// Most folders share a catalog. T3 sends just the changed accounts for a checkout.
    func providers(at path: String?) -> [WireProvider] {
        guard let tasks else { return [] }
        guard let path, let overrides = tasks.providerOverrides?[path] else { return tasks.providers }
        return tasks.providers.map { base in overrides.first { $0.id == base.id } ?? base }
    }

    func models(for task: WireTask) -> [AgentModel] {
        providers(at: task.path).first { $0.id == task.provider.id }?.models ?? []
    }

    /// An image an agent showed in a task's transcript, by the path it wrote,
    /// scaled to fit `maxPixelSize`, or nil if the host can't provide it.
    func image(taskID: String, path: String, maxPixelSize: Int) async -> Data? {
        await cachedImage(.media(taskID: taskID, path: path), key: "image/\(taskID)/\(path)", maxPixelSize: maxPixelSize)
    }

    func projectIcon(workspaceID: UUID, faviconPath: String) async -> Data? {
        await cachedImage(.projectIcon(workspaceID: workspaceID), key: "project/\(workspaceID)/\(faviconPath)", maxPixelSize: 96)
    }

    private func cachedImage(_ action: T3Action, key: String, maxPixelSize: Int) async -> Data? {
        await media.value(for: "\(maxPixelSize)/\(key)") { [weak self] in
            guard let self, case .asset(let url) = try? await retryOnReconnect({ try await self.request(action) }),
                  let (file, response) = try? await URLSession.shared.download(from: url) else { return nil }
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return await TranscriptImage.display(at: file, maxPixelSize: maxPixelSize)
        }
    }

    /// T3 signs a fresh URL for each playback so AVFoundation can seek directly.
    func mediaURL(taskID: String, path: String) async -> URL? {
        guard case .asset(let url) = try? await retryOnReconnect({
            try await self.request(.media(taskID: taskID, path: path))
        }) else { return nil }
        return url
    }

    /// An image attached to a prompt in a task's transcript as it was sent,
    /// scaled to fit `maxPixelSize`, or nil if the host can't provide it.
    func promptImage(taskID: String, messageID: String, index: Int, maxPixelSize: Int) async -> Data? {
        await media.value(for: "prompt-image/\(taskID)/\(maxPixelSize)/\(messageID)/\(index)") { [weak self] in
            let action = T3Action.promptImage(taskID: taskID, messageID: messageID, index: index, maxPixelSize: maxPixelSize)
            guard let self, case .image(let data) = try? await retryOnReconnect({ try await self.request(action) }) else { return nil }
            return await TranscriptImage.display(data, maxPixelSize: maxPixelSize)
        }
    }

    private func retryOnReconnect(_ operation: () async throws -> HostReply) async throws -> HostReply {
        do {
            return try await operation()
        } catch HostClientError.notConnected, HostClientError.disconnected {
            await waitUntilConnected(seconds: 20)
            try Task.checkCancellation()
            return try await operation()
        }
    }

    /// Waits for the connection, giving up after `seconds` of the app running:
    /// time suspended in the background counts as one second, so an app
    /// coming back still has the time to reconnect.
    private func waitUntilConnected(seconds: Int) async {
        guard !isConnected else { return }
        let connected = Observations { self.isConnected }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await ready in connected where ready { return }
            }
            group.addTask {
                for _ in 0..<seconds where !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: - Events

    func apply(_ event: T3Event) {
        switch event {
        #if os(macOS)
        case .devices(let list): devices = list
        case .previewList(let list): browsers.receive(list, on: self)
        case .preview(let preview): browsers.receive(preview, on: self)
        #endif
        case .runtimeReady:
            for topic in topicCounts.keys {
                switch topic {
                case .git, .transcript, .commands, .commandOutput: subscribe(topic)
                default: break
                }
            }
        case .tasks(let snapshot):
            let previous = tasks
            #if os(macOS)
            browsers.closeSettled(previous: previous?.tasks, current: snapshot.tasks)
            #endif
            tasks = snapshot
            if !drafts.isEmpty, previous?.providers != snapshot.providers ||
                previous?.providerOverrides != snapshot.providerOverrides || previous?.workspaces != snapshot.workspaces {
                for draft in drafts.values { previewDraft(draft) }
            }
            dropListedDrafts()
            connections?.delegate?.hostDidLoadTasks(self)
        case .sidebar(let sidebar):
            #if os(macOS)
            browsers.closeSettled(previous: tasks?.tasks, current: sidebar.tasks)
            #endif
            tasks?.apply(sidebar)
            dropListedDrafts()
            connections?.delegate?.hostDidLoadTasks(self)
        case .transcript(let taskID, let page):
            guard followsTranscript(taskID) else { return }
            transcriptErrors[taskID] = nil
            conversations.receive(page, for: taskID, shown: onPendingPromptShown)
        case .streamedMessages(let taskID, let messages):
            guard followsTranscript(taskID) else { return }
            conversations.replace(messages, in: taskID)
        case .transcriptUnavailable(let taskID, let message):
            guard followsTranscript(taskID) else { return }
            transcriptErrors[taskID] = message
        case .git(let scope, let repositories):
            guard topicCounts[.git(scope)] != nil else { return }
            gitStatuses[scope] = repositories
        }
    }

    func apply(_ event: HostEvent) {
        switch event {
        case .hello(let hello):
            self.hello = hello
        case .commands(let workspaceID, let commands):
            self.commands[workspaceID] = commands
        case .commandOutput(let workspaceID, let commandID, let output):
            let topic = HostTopic.commandOutput(workspaceID: workspaceID, commandID: commandID)
            guard (topicCounts[topic] ?? 0) > 0 else { return }
            commandOutputs[topic] = output
        case .directoryChanged(let workspaceID, let path):
            let topic = HostTopic.directory(workspaceID: workspaceID, path: path)
            guard topicCounts[topic] != nil else { return }
            listings[topic]?.cancel()
            listings[topic] = Task { [weak self] in
                guard let self, case .entries(let entries) = try? await files(.list(path: path), in: workspaceID),
                      !Task.isCancelled, directories[topic] != entries else { return }
                directories[topic] = entries
            }
        case .fileChanged(let workspaceID, let path):
            fileRevisions[.file(workspaceID: workspaceID, path: path), default: 0] += 1
        case .unknown:
            break
        }
    }
}

private extension HostRequest {
    /// Connection and view bookkeeping can race suspension or route changes.
    /// Losing that connection isn't a failed user action.
    var isAutomatic: Bool {
        switch self {
        case .activity, .subscribe, .unsubscribe: true
        default: false
        }
    }
}

extension Task where Success == Never, Failure == Never {
    /// Suspends until the calling task is cancelled.
    static func waitUntilCancelled() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(86_400))
        }
    }
}
