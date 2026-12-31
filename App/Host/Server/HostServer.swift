import Foundation
import Observation
import SystemConfiguration

/// The host: the only part of Diffs that touches projects, Git, the file
/// system and agent integrations.
///
/// Every client, the Mac's own app included, sees it through a connection:
/// requests come in, events go out for the topics each client follows. The
/// Mac's app connects over XPC (see `LocalClients`); with remote access on,
/// other devices connect through the relay end-to-end encrypted,
/// authenticated against paired devices. Agents use the host's tools over MCP: the agents this Mac runs on
/// its agent bridge, and paired agents such as ChatGPT through their gateway
/// and the relay, which may do nothing else. Feeds behind each topic run only while someone
/// follows it. When a task finishes or needs input, alerts follow the device
/// currently in use.
@MainActor
@Observable
final class HostServer {
    enum Status: Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    /// The relay connection, while remote access is on.
    private(set) var status: Status = .stopped
    private(set) var connectedDevices: [ClientDevice] = []
    private let pairing = Pairing()
    private let ledger = RequestLedger()
    private let transcriber = HostTranscriber()
    private(set) var dictation: HostDictationState = DictationModel.isInstalled ? .ready : .notInstalled {
        didSet { broadcastHello() }
    }

    /// Reachable through the relay from any network. Keeps the Mac awake while on.
    var isRemoteAccessEnabled: Bool {
        didSet {
            guard isRemoteAccessEnabled != oldValue else { return }
            UserDefaults.standard.set(isRemoteAccessEnabled, forKey: Self.remoteAccessKey)
            isRemoteAccessEnabled ? startRemoteAccess() : stopRemoteAccess()
        }
    }

    /// The name the user chose for this host, or nil to use this Mac's computer name.
    private(set) var customHostName: String? {
        didSet {
            guard customHostName != oldValue else { return }
            UserDefaults.standard.set(customHostName, forKey: Self.customHostNameKey)
            broadcastHello()
            localListener.updateName(hostName)
        }
    }

    /// The icon this host advertises for itself.
    private(set) var hostIcon: HostIcon {
        didSet {
            guard hostIcon != oldValue else { return }
            UserDefaults.standard.set(hostIcon.rawValue, forKey: Self.hostIconKey)
            broadcastHello()
        }
    }

    /// The name this host advertises to every client, itself included.
    var hostName: String { customHostName ?? Self.defaultHostName }

    /// What the pairing QR code and link carry.
    private var pairingLink: PairingLink {
        PairingLink(
            hostID: HostIdentity.hostID,
            publicKey: HostIdentity.publicKey,
            secret: pairing.secret,
            hostName: hostName,
            hostIcon: hostIcon
        )
    }

    var hello: HostHello {
        HostHello(
            hostID: HostIdentity.hostID,
            hostName: hostName,
            hostIcon: hostIcon,
            protocolVersion: HostProtocol.version,
            homeDirectory: homeDirectory,
            dictation: dictation
        )
    }

    /// Remote access as the host's own Mac UI sees it.
    var remoteAccess: WireRemoteAccess {
        let connected = Set(connectedDevices.map(\.id))
        let relayStatus: WireRemoteAccess.Status = switch status {
        case .stopped: .off
        case .starting: .starting
        case .running: .connected
        case .failed(let message): .failed(message)
        }
        return WireRemoteAccess(
            isEnabled: isRemoteAccessEnabled,
            status: relayStatus,
            pairingLink: isRemoteAccessEnabled ? pairingLink.url : nil,
            devices: pairing.devices.map {
                WirePairedDevice(id: $0.id, name: $0.name, isConnected: connected.contains($0.id), lastConnectedAt: $0.lastConnectedAt)
            },
            customHostName: customHostName,
            defaultHostName: Self.defaultHostName
        )
    }

    /// The agents Diffs works with, and whether this Mac has them.
    var agents: [(provider: AgentProvider, isInstalled: Bool)] {
        integrations.providers.map { ($0, integrations.availableProviders.contains($0)) }
    }

    @ObservationIgnored private let integrations: AgentIntegrationStore
    @ObservationIgnored private let workspaces: WorkspaceStore
    @ObservationIgnored private let sessions: TaskSessionController
    @ObservationIgnored private let orchestrator: Orchestrator
    @ObservationIgnored private let queue: PromptQueue
    @ObservationIgnored private let tasks: TaskService
    @ObservationIgnored private let media: MediaService
    @ObservationIgnored private let pullRequestService: PullRequestService
    @ObservationIgnored private var isLoadingInitialTasks = true
    @ObservationIgnored private let secrets: SecretRequests
    /// What Settings → Integrations turns on, which stays with this Mac's host.
    @ObservationIgnored let integrationSettings = IntegrationSettings()
    let agentLoad = AgentLoad()
    @ObservationIgnored private let antigravity: AntigravityAgentAdapter
    @ObservationIgnored private let tasksFeed: TasksFeed
    @ObservationIgnored private var feeds: [HostTopic: any TopicFeed] = [:]
    @ObservationIgnored private var connections: [UUID: ServerConnection] = [:]
    @ObservationIgnored private var listener: RelayListener?
    /// Phones pushed an alert since Diffs last came to the front anywhere.
    @ObservationIgnored private var alertedDevices: Set<UUID> = []
    @ObservationIgnored private let localListener = LocalListener()
    @ObservationIgnored private var awakeActivity: (any NSObjectProtocol)?
    @ObservationIgnored private let tools: ToolServer
    @ObservationIgnored private let taskWorkspaces: TaskWorkspaces
    @ObservationIgnored private let pullRequestWatcher: PullRequestWatcher
    /// Requests and agents' tool calls being answered, whose replies a restart would lose.
    @ObservationIgnored private var answering = 0
    /// The browser each of this Mac's chats has open, which the window shows beside it.
    @ObservationIgnored let browsers = AgentBrowsers()
    /// The simulator each of this Mac's chats shows beside it.
    @ObservationIgnored let simulators = AgentSimulators()

    @ObservationIgnored private let homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)

    private static let remoteAccessKey = "companion.enabled"
    private static let customHostNameKey = "host.name"
    private static let hostIconKey = "host.icon"
    /// Unauthenticated connections are dropped after this long.
    private static let authenticationTimeout: Duration = .seconds(30)

    static let defaultHostName: String = {
        guard let name = SCDynamicStoreCopyComputerName(nil, nil) as String?, !name.isEmpty else { return "Mac" }
        return name
    }()

    init() {
        let savedName = UserDefaults.standard.string(forKey: Self.customHostNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        customHostName = savedName?.isEmpty == false ? savedName : nil
        hostIcon = UserDefaults.standard.string(forKey: Self.hostIconKey).flatMap(HostIcon.init(rawValue:)) ?? .default
        let store = WorkspaceStore()
        workspaces = store
        let bridge = AgentBridgeServer()
        let instructions = AgentInstructions(projectFolders: { directory in store.folders(forDirectory: directory) })
        let antigravity = AntigravityAgentAdapter(bridge: bridge, instructions: instructions)
        self.antigravity = antigravity
        let codex = CodexAgentAdapter(bridge: bridge, instructions: instructions)
        let claude = ClaudeAgentAdapter(bridge: bridge, instructions: instructions)
        integrations = AgentIntegrationStore(adapters: [codex, claude, antigravity], settings: integrationSettings)
        agentLoad.start {
            claude.workerPIDs + [codex.serverPID, antigravity.serverPID].compactMap { $0 }
        }
        sessions = TaskSessionController(integrations: integrations)
        orchestrator = Orchestrator(integrations: integrations, directory: bridge.storage)
        queue = PromptQueue(integrations: integrations, file: bridge.storage.appending(path: "queued-prompts.json"))
        tasks = TaskService(integrations: integrations, sessions: sessions, workspaces: workspaces, queue: queue, orchestrator: orchestrator)
        media = MediaService(integrations: integrations)
        let pullRequests = PullRequestTracker(file: bridge.storage.appending(path: "pull-requests.json"))
        pullRequestService = PullRequestService(tracker: pullRequests)
        pullRequestWatcher = PullRequestWatcher(
            orchestrator: orchestrator, tracker: pullRequests, file: bridge.storage.appending(path: "pull-request-watches.json"))
        taskWorkspaces = TaskWorkspaces(file: bridge.storage.appending(path: "task-workspaces.json"))
        secrets = SecretRequests(integrations: integrations)
        tasksFeed = TasksFeed(
            integrations: integrations, sessions: sessions, workspaces: workspaces, orchestrator: orchestrator, queue: queue,
            pullRequests: pullRequests, pullRequestWatcher: pullRequestWatcher, taskWorkspaces: taskWorkspaces,
            agentLoad: agentLoad)
        tools = ToolServer(settings: integrationSettings) { [integrations, orchestrator] meta in
            await integrations.waitForTasks()
            guard let id = integrations.toolCaller(meta: meta) else { return nil }
            return await orchestrator.caller(for: id)
        }
        isRemoteAccessEnabled = UserDefaults.standard.bool(forKey: Self.remoteAccessKey)
        feeds[.tasks] = tasksFeed
        tasksFeed.start { [weak self] event in self?.publish(event, to: .tasks) }
        integrations.onStatusChange = { [orchestrator, queue, browsers, simulators, tasksFeed, pullRequestWatcher] thread in
            orchestrator.observe(thread)
            pullRequestWatcher.observe(thread)
            tasksFeed.observe(thread)
            queue.observe(thread)
            browsers.observe(thread)
            simulators.observe(thread)
        }
        queue.onSend = { [weak self] in
            guard let self else { return }
            publishTasks()
        }
        queue.deliver = { [weak self] entry, thread in
            guard let self else { return }
            if let ceiling = entry.ceiling,
               !ceiling.allows(thread.permissionMode ?? integrations.defaultPermissionMode, pending: thread.pendingPermissionMode) {
                throw IntegrationError(message: "The chat’s permissions changed. Review the queued message before sending it.")
            }
            let reply = await tasks.prompt(entry.text, images: entry.images, toTask: thread.id, from: entry.requester)
            if case .failed(let message) = reply { throw IntegrationError(message: message) }
            feeds[.transcript(taskID: thread.id)]?.refresh()
        }
        integrations.onBackgroundSessionsChange = { [orchestrator] in orchestrator.settleSoon() }
        integrations.onAttention = { [orchestrator] thread in orchestrator.attention(thread) }
        orchestrator.onAlert = { [weak self] thread in self?.alert(about: thread) }
        orchestrator.onSettleItself = { [weak self] thread in
            guard let self else { return }
            sessions.settle(thread)
            publishTasks()
        }
        integrations.onThreadRemoved = { [orchestrator, queue, browsers, simulators, taskWorkspaces, pullRequestWatcher] id in
            orchestrator.sessionRemoved(id)
            pullRequestWatcher.remove(id)
            queue.remove(id)
            taskWorkspaces.remove(id)
            browsers.close(id)
            simulators.close(id)
        }
        integrations.onThreadSettled = { [browsers, simulators] id in
            browsers.close(id)
            simulators.close(id)
        }
        NotificationRouting.shared.onCameToFront = { [weak self] device in self?.clearAlerts(except: device) }
        let mediaHosting = MacMediaHosting()
        mediaHosting.removeExpiredHourly()
        tools.register(HostTools(
            integrations: integrations, secrets: secrets, mediaHosting: mediaHosting, snapshot: { [tasksFeed] in tasksFeed.snapshot() },
            defaultMode: { [integrationSettings] in integrationSettings.defaultPermissionMode },
            perform: { [weak self] request, actor in
                await self?.performTool(request, as: actor) ?? .failed(message: "This host has stopped.")
            },
            refreshTranscript: { [weak self] id in self?.feeds[.transcript(taskID: id)]?.refresh() }
        ).tools)
        tools.register(BrowserTools(browsers: browsers).tools, isEnabled: { $0.isBrowserEnabled })
        tools.register(PullRequestTools(watcher: pullRequestWatcher, tracker: pullRequests, integrations: integrations).tools)
        // Once simulators are listed, a Mac without either SDK stops offering their tools.
        tools.register(SimulatorTools(simulators: simulators).tools, isEnabled: { [simulators] in
            $0.isSimulatorEnabled && simulators.isAvailable
        })
        bridge.onMCP = { [weak self, tools] body in
            self?.answering += 1
            defer { self?.answering -= 1 }
            return await tools.handle(body, as: .localAgent)
        }
        // Agents still running from before a relaunch call the tools at the
        // saved endpoint, whose port the last host may take a moment to free.
        Task {
            var delay = Duration.seconds(1)
            while (try? await bridge.start()) == nil {
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, .seconds(30))
            }
        }
        Task { [weak self] in
            guard let self else { return }
            await integrations.refresh()
            isLoadingInitialTasks = false
            if connections.values.contains(where: { $0.topics.contains(.tasks) && $0.device?.kind != .agent }) {
                tasksFeed.refreshPullRequests()
            }
        }
        if isRemoteAccessEnabled { startRemoteAccess() }
    }

    /// The account and usage a provider reports, for Settings → Agents.
    func usage(of provider: AgentProvider) async throws -> AgentUsageSnapshot {
        switch provider {
        case .codex:
            // A separate, short-lived connection keeps Settings independent of
            // enabled integrations and can't interrupt an active conversation.
            let reader = CodexAgentAdapter(bridge: AgentBridgeServer(), instructions: AgentInstructions())
            defer { reader.setEnabled(false) }
            return try await reader.usageSnapshot()
        case .claude:
            return try await ClaudeUsageReader.read()
        case .antigravity:
            // Through the adapter's live server.
            return try await antigravity.usageSnapshot()
        }
    }

    // MARK: - Connections

    /// Connects this Mac's own app. The caller says hello once it's ready to.
    func connectLocally(onEvent: @escaping (HostEvent) -> Void) -> ServerConnection {
        let connection = ServerConnection(isLocal: true, send: onEvent)
        connections[connection.id] = connection
        return connection
    }

    func disconnect(_ connection: ServerConnection) {
        connection.preserveTranscriptsForReconnect()
        NotificationRouting.shared.remove(connectionID: connection.id)
        connections[connection.id] = nil
        if connection.isLocal, !connections.values.contains(where: \.isLocal) {
            // Nobody on this Mac looks at a chat any more.
            NotificationRouting.shared.macTaskID = nil
            integrations.setViewedThread(nil)
        }
        pruneFeeds()
        updateConnectedDevices()
    }

    /// Revokes a device and disconnects it if it's online.
    func forgetDevice(_ id: UUID) {
        guard let device = pairing.devices.first(where: { $0.id == id }) else { return }
        pairing.remove(device)
        for connection in connections.values where connection.device?.id == id {
            connection.close()
        }
    }

    /// Pairs an agent's gateway the user approved on this Mac, such as
    /// ChatGPT's, turning remote access on for it to reach this host. It can
    /// only use the host's tools, as far as `access` lets it, and removing it
    /// in Settings revokes it.
    func pairAgent(named name: String, access: AgentAccess) -> (device: ClientDevice, token: String) {
        let device = ClientDevice(id: UUID(), name: name, kind: .agent)
        let token = pairing.pair(agent: device, access: access)
        isRemoteAccessEnabled = true
        return (device, token)
    }

    /// Takes a client's connection, which authenticates as a paired device.
    private func accept(_ channel: NoiseChannel<ClientFrame>) {
        // The connection owns its channel; the channel only refers back weakly.
        let connection = ServerConnection(isLocal: false, send: { event in
            channel.send(ServerFrame.event(event))
        }, close: { channel.close() })
        connections[connection.id] = connection
        channel.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            connection.sendHello(self.hello)
        }
        channel.onMessage = { [weak self, weak channel, weak connection] frame in
            guard let self, let channel, let connection else { return }
            Task {
                let reply = await self.handle(frame.request, from: connection, key: frame.key)
                let isMedia = switch reply {
                case .image, .mediaRange, .page: true
                default: false
                }
                channel.send(ServerFrame.reply(id: frame.id, reply: reply), isMedia: isMedia)
                if connection.isAuthenticated, let version = frame.protocolVersion, version >= HostProtocol.binaryFrameVersion {
                    channel.binary = true
                }
            }
        }
        channel.onClose = { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            self.disconnect(connection)
        }
        channel.start()
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: Self.authenticationTimeout)
            guard let connection, !connection.isAuthenticated, self != nil else { return }
            connection.close()
        }
    }

    private func authenticate(_ connection: ServerConnection, as device: ClientDevice) {
        // A device that reconnects after its socket dropped replaces the stale
        // connection, whose foreground presence would otherwise keep steering
        // alerts. Connections that never reported presence, such as several
        // calls from an agent's gateway at once, share their device.
        for other in connections.values where other !== connection && other.device?.id == device.id && other.reportsActivity {
            NotificationRouting.shared.remove(connectionID: other.id)
            other.close()
        }
        connection.authenticated(as: device, hello: hello)
        updateConnectedDevices()
    }

    private func updateConnectedDevices() {
        var seen = Set<UUID>()
        connectedDevices = connections.values.compactMap(\.device).filter { seen.insert($0.id).inserted }
    }

    /// Broadcasts this host's updated details to every connected client.
    private func broadcastHello() {
        let hello = self.hello
        for connection in connections.values where connection.isAuthenticated {
            connection.sendHello(hello)
        }
    }

    // MARK: - Requests

    /// Answers a client's request. One sent with a key is performed once per
    /// device; see `RequestLedger`.
    func handle(_ request: HostRequest, from connection: ServerConnection, key: UUID? = nil) async -> HostReply {
        switch request {
        case .pair(let secret, let device):
            guard let token = pairing.pair(secret: secret, device: device) else {
                return .failed(message: "That pairing link has expired. Use the current one from Diffs Settings on \(hostName).")
            }
            authenticate(connection, as: device)
            return .paired(token: token)
        case .authenticate(let token, let deviceID):
            guard let paired = pairing.authenticate(token: token, deviceID: deviceID) else {
                return .failed(message: "This device is no longer paired with \(hostName). Pair it again from Diffs Settings there.")
            }
            authenticate(connection, as: ClientDevice(id: paired.id, name: paired.name, kind: paired.kind ?? .app))
            return .done
        default:
            guard connection.isAuthenticated else { return .failed(message: "Pair with this host first.") }
            // An agent's gateway only uses the host's tools, which act for it.
            if connection.device?.kind == .agent {
                guard case .mcp = request else { return .failed(message: "This device can only use the host’s tools.") }
            }
            // Activity updates record their own use. Going into the background doesn't count.
            if !connection.isLocal {
                switch request {
                case .activity: break
                default: NotificationRouting.shared.used(connectionID: connection.id)
                }
            }
            guard let key else { return await handleAuthenticated(request, from: connection) }
            let client = connection.device?.id.uuidString ?? "local"
            return await ledger.perform(key, for: client) { [weak self, connection] in
                await self?.handleAuthenticated(request, from: connection) ?? HostReply.failed(message: "This host has stopped.")
            }
        }
    }

    /// Performs a tool's request as the device that called the tool, for the
    /// session it calls from, the way a connected client's request would go.
    private func performTool(_ request: HostRequest, as actor: HostTools.Actor) async -> HostReply {
        let connection = ServerConnection(isLocal: false, send: { _ in })
        connection.authenticated(as: actor.device)
        connection.caller = actor.caller
        connection.promptCeiling = actor.promptCeiling
        return await handleAuthenticated(request, from: connection)
    }

    private func handleAuthenticated(_ request: HostRequest, from connection: ServerConnection) async -> HostReply {
        await whileAnswering { await answer(request, from: connection) }
    }

    /// Does something a restart would cut off.
    func whileAnswering<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        answering += 1
        defer { answering -= 1 }
        return try await body()
    }

    private func answer(_ request: HostRequest, from connection: ServerConnection) async -> HostReply {
        if request.concernsTask { await integrations.waitForTasks() }
        switch request {
        case .pair, .authenticate:
            return .done
        case .mcp(let message):
            guard let device = connection.device, device.kind == .agent else { return .hostOnly }
            let access = pairing.devices.first { $0.id == device.id }?.access ?? .readOnly
            return .mcp(message: await tools.handle(message, as: .paired(device, access)) ?? Data())
        case .setDictationEnabled(let enabled):
            guard connection.isLocal else { return .hostOnly }
            guard dictation == (enabled ? .notInstalled : .ready) else { return .done }
            dictation = enabled ? .downloading : .removing
            defer { dictation = DictationModel.isInstalled ? .ready : .notInstalled }
            do {
                if enabled { try await DictationModel.install() }
                else { try await DictationModel.remove() }
                return .done
            } catch {
                return .failed(message: error.localizedDescription)
            }
        case .transcribe(let audio):
            guard dictation == .ready else {
                return .failed(message: "Download the dictation model on this Mac first.")
            }
            do { return .transcription(try await transcriber.transcribe(audio)) }
            catch { return .failed(message: error.localizedDescription) }
        case .unsupported:
            return .unsupported
        case .activity(let activity):
            let wasInactive = connection.activity?.isActive == false
            connection.activity = activity
            if connection.isLocal {
                NotificationRouting.shared.macTaskID = activity.taskID
                integrations.setViewedThread(activity.isActive ? activity.taskID : nil)
            } else if let device = connection.device {
                NotificationRouting.shared.update(activity, deviceID: device.id, connectionID: connection.id)
            }
            if wasInactive, activity.isActive, let taskID = activity.taskID,
               connection.topics.contains(.transcript(taskID: taskID)) {
                tasksFeed.refreshPullRequests(taskID: taskID)
            }
            return .done
        case .registerPush(let registration):
            if let id = connection.device?.id { pairing.registerPush(registration, forDevice: id) }
            return .done
        case .followTranscript(let taskID, let subscription):
            return subscribe(connection, to: .transcript(taskID: taskID), transcript: subscription)
        case .earlierTranscript(let taskID, let subscription):
            let topic = HostTopic.transcript(taskID: taskID)
            guard connection.topics.contains(topic), let feed = feeds[topic] as? TranscriptFeed,
                  case .transcript(_, let messages) = feed.current else {
                return .failed(message: "Earlier messages aren’t available right now.")
            }
            if connection.needsHistory(messages, taskID: taskID, subscription: subscription) {
                do { try await feed.loadEarlier() }
                catch { return .failed(message: error.localizedDescription) }
            }
            if case .transcript(_, let updated) = feed.current {
                connection.sendEarlier(updated, taskID: taskID, subscription: subscription, hasOlder: feed.hasOlder)
            }
            return .done
        case .subscribe(.unknown):
            return .unsupported
        case .subscribe(.remoteAccess) where !connection.isLocal:
            return .hostOnly
        case .subscribe(let topic):
            return subscribe(connection, to: topic)
        case .unsubscribe(let topic):
            connection.unsubscribe(topic)
            pruneFeeds()
            return .done
        case .agentUsage(let provider):
            guard integrations.availableProviders.contains(provider) else {
                return .failed(message: "This agent is no longer available on this host.")
            }
            do {
                return .agentUsage(try await usage(of: provider))
            } catch {
                return .failed(message: "Couldn’t load usage for \(provider.name).")
            }
        case .icon(let key):
            guard let url = workspaces.workspaces.first(where: { $0.customIconFilename == key })?.customIconURL,
                  let data = try? Data(contentsOf: url) else {
                return .failed(message: "That icon is no longer available.")
            }
            return .icon(data: data)
        case .page(let taskID, let key):
            return await media.page(key, inTask: taskID)
        case .image(let taskID, let path, let maxPixelSize, let pageKey):
            return await media.image(path, maxPixelSize: maxPixelSize, inTask: taskID, pageKey: pageKey)
        case .mediaRange(let taskID, let path, let offset, let length):
            return await media.mediaRange(path, offset: offset, length: length, inTask: taskID)
        case .promptImage(let taskID, let messageID, let index, let maxPixelSize):
            return await media.promptImage(index, of: messageID, maxPixelSize: maxPixelSize, inTask: taskID)
        case .scratchpadImage(let key, let maxPixelSize):
            guard workspaces.workspaces.contains(where: { $0.scratchpad.contains { $0.imageFiles.contains(key) } }),
                  let data = await TranscriptImage.display(at: ScratchpadEntry.directory.appending(path: key), maxPixelSize: maxPixelSize) else {
                return .failed(message: "That image is no longer available.")
            }
            return .image(data: data)
        case .refreshTasks:
            await integrations.refresh()
            return .done
        case .openedPullRequest(let taskID):
            tasksFeed.refreshPullRequests(taskID: taskID, freshListing: true)
            return .done
        case .pullRequest(let url, let action):
            return await pullRequestService.perform(action, on: url)
        case .task(_, .openTerminal) where !connection.isLocal:
            return .hostOnly
        case .task(let id, .settle) where connection.caller == id:
            // An agent settling its own session finishes its turn first.
            guard integrations.threads.contains(where: { $0.id == id }) else { return .failed(message: "This task no longer exists.") }
            orchestrator.settleWhenDone(id)
            return .done
        case .task(let id, let action):
            switch action {
            case .settle, .restore: orchestrator.cancelSettling(id)
            default: break
            }
            let reply = await tasks.perform(action, onTask: id, byPerson: connection.device?.kind != .agent, caller: connection.caller)
            // Reconcile optimistic client actions before acknowledging them.
            publishTasks()
            if case .rewound(let messages, let images) = reply,
               let feed = feeds[.transcript(taskID: id)] as? TranscriptFeed {
                feed.rewound(to: messages)
                if connection.pagesTranscript(id) { return .transcriptRewound(images: images) }
            }
            return reply
        case .compose(let provider, let workspaceID, let settings, let checkout, let standalone, let worktreePrompt):
            let reply = await tasks.compose(provider: provider, workspaceID: workspaceID, settings: settings,
                                            checkout: checkout, worktreePrompt: worktreePrompt)
            if case .task(let id) = reply, standalone != true, let device = connection.device, device.kind == .agent {
                orchestrator.started(id, by: device, caller: connection.caller)
            }
            return reply
        case .prompt(let taskID, let text, let images, let queueID):
            // Anyone else's prompt takes the session back up, as it would once settled.
            orchestrator.cancelSettling(taskID)
            let reply = await tasks.prompt(text, images: images, toTask: taskID, queueID: queueID, from: connection.caller, ceiling: connection.promptCeiling)
            publishTasks()
            feeds[.transcript(taskID: taskID)]?.refresh()
            return reply
        case .savePromptFiles(let files):
            do { return .promptFiles(paths: try await PromptAttachments.save(files).map { $0.path(percentEncoded: false) }) }
            catch { return .failed(message: error.localizedDescription) }
        case .skills(let taskID, let provider, let workspaceID):
            return await tasks.skills(forTask: taskID, provider: provider, workspaceID: workspaceID)
        case .interrupt(let taskID):
            return await tasks.interrupt(taskID, byPerson: connection.device?.kind != .agent, caller: connection.caller)
        case .addWorkspace(let paths):
            guard connection.isLocal else { return .hostOnly }
            let reply = WorkspaceService(workspaces: workspaces).add(paths: paths)
            // Clients list the project before the reply, so they open it.
            publishTasks()
            return reply
        case .workspace(let id, let action):
            guard let workspace = workspace(id) else { return .missingProject }
            let reply = WorkspaceService(workspaces: workspaces).perform(action, on: workspace, isLocal: connection.isLocal)
            if case .setFolders = action {
                // Clients see the folders and their status before the reply.
                publishTasks()
                await refreshGit(of: id)
            }
            return reply
        case .command(let workspaceID, let commandID, let action):
            guard let workspace = workspace(workspaceID),
                  let command = workspace.commands.first(where: { $0.id == commandID }) else {
                return .failed(message: "That command is no longer available.")
            }
            return WorkspaceService(workspaces: workspaces).perform(action, on: command, in: workspace)
        case .git(let workspaceID, let repository, let operation):
            guard let workspace = workspace(workspaceID) else { return .missingProject }
            let reply = await GitService.handle(operation, in: repository, workspace: workspace, isLocal: connection.isLocal)
            // Clients see the new status before the reply, so they act on it.
            if operation.changesStatus { await refreshGit(of: workspaceID) }
            return reply
        case .files(let workspaceID, let request):
            guard let workspace = workspace(workspaceID) else { return .missingProject }
            return await FileService.handle(request, in: workspace, isLocal: connection.isLocal)
        case .setRemoteAccess(let isEnabled):
            guard connection.isLocal else { return .hostOnly }
            isRemoteAccessEnabled = isEnabled
            return .done
        case .setHostName(let name):
            guard connection.isLocal else { return .hostOnly }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            customHostName = trimmed.isEmpty ? nil : trimmed
            return .done
        case .setHostIcon(let icon):
            guard connection.isLocal else { return .hostOnly }
            hostIcon = icon
            return .done
        case .forgetDevice(let id):
            guard connection.isLocal else { return .hostOnly }
            forgetDevice(id)
            return .done
        }
    }

    private func workspace(_ id: UUID) -> Workspace? {
        workspaces.workspaces.first { $0.id == id }
    }

    // MARK: - Feeds

    private func subscribe(_ connection: ServerConnection, to topic: HostTopic,
                           transcript: TranscriptSubscription? = nil) -> HostReply {
        guard let feed = feed(for: topic) else { return .failed(message: "That’s no longer available on this host.") }
        let alreadyFollowing = connection.topics.contains(topic)
        connection.subscribe(topic, transcript: transcript)
        let history = feed as? TranscriptFeed
        if history?.resume(transcript?.window) != true, let current = feed.current {
            connection.deliver(current, for: topic, hasOlder: history?.hasOlder == true)
        }
        feed.refresh()
        switch topic {
        // A notification can request another snapshot just to validate its
        // destination. Keep Git discovery off the transcript delivery path.
        case .tasks where !alreadyFollowing && !isLoadingInitialTasks && connection.device?.kind != .agent:
            Task(priority: .utility) { [tasksFeed] in tasksFeed.refreshPullRequests() }
        case .transcript(let taskID):
            Task(priority: .utility) { [tasksFeed] in tasksFeed.refreshPullRequests(taskID: taskID) }
        default:
            break
        }
        return .done
    }

    private func feed(for topic: HostTopic) -> (any TopicFeed)? {
        if let feed = feeds[topic] { return feed }
        let feed: any TopicFeed
        switch topic {
        case .unknown:
            return nil
        case .tasks:
            return tasksFeed
        case .remoteAccess:
            feed = RemoteAccessFeed(server: self)
        case .transcript(let taskID):
            guard integrations.threads.contains(where: { $0.id == taskID }) else { return nil }
            feed = TranscriptFeed(taskID: taskID, integrations: integrations)
        case .git(let scope):
            guard let workspace = workspace(scope.workspaceID) else { return nil }
            feed = GitFeed(scope: scope, workspace: workspace)
        case .commands(let workspaceID):
            guard let workspace = workspace(workspaceID) else { return nil }
            feed = CommandsFeed(workspace: workspace)
        case .commandOutput(let workspaceID, let commandID):
            guard let command = workspace(workspaceID)?.commands.first(where: { $0.id == commandID }) else { return nil }
            feed = CommandOutputFeed(workspaceID: workspaceID, command: command)
        case .backgroundSessionOutput(let workspaceID, let sessionID):
            guard workspace(workspaceID) != nil else { return nil }
            feed = BackgroundSessionOutputFeed(workspaceID: workspaceID, sessionID: sessionID, integrations: integrations)
        case .directory(let workspaceID, let path):
            guard let workspace = workspace(workspaceID), workspace.access.allows(path) else { return nil }
            feed = DirectoryFeed(workspaceID: workspaceID, path: path)
        case .file(let workspaceID, let path):
            guard let workspace = workspace(workspaceID), workspace.access.allows(path) else { return nil }
            feed = FileFeed(workspaceID: workspaceID, path: path)
        }
        feeds[topic] = feed
        feed.start { [weak self] event in self?.publish(event, to: topic) }
        return feed
    }

    private func publish(_ event: HostEvent, to topic: HostTopic) {
        for connection in connections.values {
            connection.deliver(event, for: topic, hasOlder: (feeds[topic] as? TranscriptFeed)?.hasOlder == true)
        }
    }

    private func publishTasks() {
        // Until they're listed, those missing would look deleted.
        guard integrations.hasListedTasks else { return }
        publish(.tasks(tasksFeed.snapshot()), to: .tasks)
    }

    /// Stops feeds nobody follows anymore.
    private func pruneFeeds() {
        let followed = connections.values.filter(\.isAuthenticated).reduce(into: Set<HostTopic>()) { $0.formUnion($1.topics) }
        for (topic, feed) in feeds where topic != .tasks && !followed.contains(topic) {
            feed.stop()
            feeds[topic] = nil
        }
    }

    private func refreshGit(of workspaceID: UUID) async {
        let gitFeeds = feeds.values.compactMap { $0 as? GitFeed }.filter { $0.scope.workspaceID == workspaceID }
        for feed in gitFeeds { await feed.update() }
    }

    // MARK: - Remote access

    /// Opens the host to paired devices: on the local network, and through
    /// the relay from anywhere.
    private func startRemoteAccess() {
        // Development builds must not compete with the installed app's remote
        // access, unless they're pointed at their own relay.
        #if DEBUG
        guard ProcessInfo.processInfo.environment["DIFFS_RELAY_URL"] != nil else { return }
        #endif
        guard listener == nil else { return }
        let listener = RelayListener()
        listener.onStateChange = { [weak self] state in
            switch state {
            case .starting: self?.status = .starting
            case .ready: self?.status = .running
            case .failed(let message): self?.status = .failed(message)
            }
        }
        listener.onChannel = { [weak self] channel in self?.accept(channel) }
        listener.onPushTokenUnregistered = { [weak self] token in self?.pairing.removePushToken(token) }
        self.listener = listener
        listener.start()
        localListener.onChannel = { [weak self] channel in self?.accept(channel) }
        localListener.start(name: hostName)
        #if DEBUG
        FileHandle.standardError.write(Data("Diffs pairing link: \(pairingLink.url?.absoluteString ?? "")\n".utf8))
        #endif
        // A sleeping Mac can't answer the relay.
        awakeActivity = ProcessInfo.processInfo.beginActivity(
            options: .idleSystemSleepDisabled, reason: "Diffs remote access is on"
        )
    }

    private func stopRemoteAccess() {
        listener?.stop()
        listener = nil
        localListener.stop()
        if let awakeActivity { ProcessInfo.processInfo.endActivity(awakeActivity) }
        awakeActivity = nil
        for connection in connections.values where !connection.isLocal {
            NotificationRouting.shared.remove(connectionID: connection.id)
            connection.close()
            connections[connection.id] = nil
        }
        pruneFeeds()
        updateConnectedDevices()
        status = .stopped
    }

    // MARK: - Ending

    /// Something is changing hands that's over in a moment, which a restart waits for.
    var isBusy: Bool {
        sessions.isOpening || !integrations.stoppingThreadIDs.isEmpty || !integrations.deletingThreadIDs.isEmpty
            || !integrations.renamingThreadIDs.isEmpty || !integrations.rewindingThreadIDs.isEmpty || queue.isSending || answering > 0
    }

    /// The chats at work now, newest first.
    var workingChats: [AgentThread] {
        integrations.threads.filter { $0.status.isWorking && !$0.isSubagent && !$0.isSideChat }.sorted(by: AgentThread.newestFirst)
    }

    /// What's under way that a restart would touch, named as in the middle of a sentence.
    var work: HostLifecycle.Work {
        var work = HostLifecycle.Work()
        func name(_ thread: AgentThread) -> String { "“\(thread.title.isEmpty ? "Untitled chat" : thread.title)”" }
        // Antigravity's server is the host's own child; the others run on their own.
        for thread in integrations.threads {
            if thread.isSideChat {
                // Only this host has it, so it stays while anyone may be reading it.
                if thread.status.isWorking || connections.values.contains(where: \.isAuthenticated) {
                    work.interruptible.append("a side chat")
                } else {
                    work.resumable.append("a side chat")
                }
            } else if thread.status.isWorking {
                if thread.provider == .antigravity { work.interruptible.append(name(thread)) } else { work.resumable.append(name(thread)) }
            }
        }
        for session in integrations.backgroundSessions {
            if session.provider == .antigravity { work.interruptible.append(session.title) } else { work.resumable.append(session.title) }
        }
        // Codex asks once, of this host; what Claude asks waits in its hook.
        for interaction in integrations.interactions where SecretRequests.isRequest(interaction.id) || interaction.taskID.hasPrefix(AgentProvider.codex.rawValue + ":") {
            work.interruptible.append("a question from an agent")
        }
        for workspace in workspaces.workspaces {
            for command in workspace.commands where command.isRunning {
                work.interruptible.append("“\(command.displayTitle)” in \(workspace.name)")
            }
        }
        if browsers.isRecording || simulators.isRecording { work.interruptible.append("a screen recording") }
        // Pages end with the host, and those nobody uses close by themselves.
        if browsers.hasTabs { work.interruptible.append("a browser tab") }
        if !simulators.agentUsing.isEmpty { work.resumable.append("a simulator") }
        return work
    }

    /// Stops every agent shown in Diffs with what it left running, every
    /// command and every recording, as each one's stop button would.
    func stopEverything() async {
        // First of all, so no other device starts something meanwhile.
        stopRemoteAccess()
        queue.isHeld = true
        pullRequestWatcher.hold()
        let running = workspaces.workspaces.flatMap(\.commands).filter(\.isRunning)
        var isDone = false
        Task {
            async let commands: Void = Self.stop(running)
            // Agents that carried on from an earlier host may not be listed yet.
            await integrations.waitForTasks()
            // An idle session's subagents can still be working. All at once, so
            // one that won't answer doesn't hold up the others.
            let withWorkingDescendants = orchestrator.sessionsWithWorkingDescendants()
            let stops = integrations.threads
                .filter { !$0.isSubagent && ($0.status.isWorking || withWorkingDescendants.contains($0.id)) }
                .map { thread in Task { try? await orchestrator.stop(thread) } }
            for stop in stops { await stop.value }
            let ends = Set(integrations.backgroundSessions.map(\.taskID)).compactMap(integrations.thread)
                .map { thread in Task { try? await integrations.endBackgroundWork(thread) } }
            for end in ends { await end.value }
            await browsers.stopRecordings()
            await simulators.stopRecordings()
            await commands
            isDone = true
        }
        // An agent that won't answer doesn't keep the host from stopping.
        for _ in 0..<200 where !isDone { try? await Task.sleep(for: .milliseconds(100)) }
        for command in running where command.isRunning { command.terminate() }
    }

    /// Interrupts commands, then asks harder of those that carry on.
    private static func stop(_ commands: [Command]) async {
        for _ in 0..<3 {
            for command in commands where command.isRunning { command.stop() }
            for _ in 0..<20 where commands.contains(where: \.isRunning) { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }

    /// Drops every client, so what they ask next waits for the next host.
    func close() {
        stopRemoteAccess()
    }

    func flushSaves() {
        integrations.flushSaves()
        workspaces.flush()
        taskWorkspaces.flush()
    }

    private func alert(about thread: AgentThread) {
        let pushDevices = status == .running ? pairing.devices : []
        guard let destination = NotificationRouting.shared.destination(for: thread.id, pushDevices: pushDevices) else { return }
        // Alerts name a task's project, which a task relocated into a
        // linked worktree keeps, rather than the worktree folder.
        let workspace = workspaces.workspace(for: thread)
        let projectName = workspace?.name ?? thread.projectName
        let icon = ProjectNotificationIcon.pngData(at: workspace?.customIconURL)
        let statusText = thread.status.rawValue
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatTitle = title.isEmpty ? "Untitled chat" : title
        switch destination {
        case .mac:
            NotificationRouting.shared.mac?.alert(
                taskID: thread.id, projectName: projectName, status: statusText, chatTitle: chatTitle, projectIcon: icon)
        case .push(let deviceID, let push):
            guard let listener else { return }
            listener.push(RelayPushAlert(
                token: push.token,
                environment: push.environment,
                title: projectName,
                // Leave room for routing and status even with a long, multibyte chat title.
                subtitle: String(chatTitle.unicodeScalars.prefix(256)),
                body: statusText,
                taskID: thread.id,
                projectIcon: icon
            ))
            alertedDevices.insert(deviceID)
        }
    }

    /// Diffs in front on one device means everything's been seen, so this
    /// Mac drops its alerts and badge, and each phone alerted since the last
    /// time is pushed to do the same. The device in front clears its own.
    private func clearAlerts(except device: UUID?) {
        NotificationRouting.shared.mac?.clearAlerts()
        let alerted = alertedDevices
        alertedDevices = []
        guard let listener else { return }
        for paired in pairing.devices where paired.id != device && alerted.contains(paired.id) {
            guard let push = paired.push else { continue }
            listener.push(RelayPushClear(token: push.token, environment: push.environment))
        }
    }
}

private extension HostReply {
    static let missingProject = HostReply.failed(message: "That project is no longer on this host.")
}

private extension HostRequest {
    /// Can only be answered once the host has its tasks. Unfollowing one waits
    /// too, to come after the request that followed it.
    var concernsTask: Bool {
        // Lists them all, so a new request has to choose.
        switch self {
        case .mcp, .followTranscript, .subscribe(.transcript), .unsubscribe(.transcript), .openedPullRequest, .task, .skills,
             .compose, .prompt, .interrupt, .page, .image, .mediaRange, .promptImage: true
        case .pair, .authenticate, .activity, .registerPush, .subscribe, .unsubscribe, .earlierTranscript, .icon, .scratchpadImage,
             .agentUsage, .refreshTasks, .pullRequest, .addWorkspace, .workspace, .command, .git, .files, .setRemoteAccess,
             .setHostName, .setHostIcon, .forgetDevice, .setDictationEnabled, .transcribe, .savePromptFiles, .unsupported: false
        }
    }
}
