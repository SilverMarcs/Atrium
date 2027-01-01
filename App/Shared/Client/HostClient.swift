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

    /// How a paired host is reached.
    nonisolated enum Route: Sendable {
        case localNetwork
        case relay
    }

    enum Authentication {
        /// The Mac's own host, which the system vouches for, or the demo's.
        case none
        case pair(secret: String)
        case token(String)
    }

    let id: String
    /// Whether this is the host running in this app.
    let isLocal: Bool
    /// Whether this is the demo's, which plays sample chats.
    let isDemo: Bool
    private(set) var pairedHost: PairedHost?
    private(set) var state: State = .connecting {
        didSet { if state != oldValue { notify(.state(state)) } }
    }
    /// How the connection in use reaches a paired host.
    private(set) var route: Route?
    private(set) var hello: HostHello?
    /// The latest failed action, shown as an alert.
    var actionError: String?

    @ObservationIgnored private var hostTasks: WireTasksSnapshot?
    @ObservationIgnored private var taskUpdates: [OptimisticTaskUpdate] = [] { didSet { applyTaskUpdates() } }
    /// The host's tasks, projects and agents, with actions this client sent
    /// shown before the host confirms them. Keep the same observable store
    /// across snapshots so readers stay subscribed to their own rows.
    private(set) var tasks: HostTasks?

    private func applyTaskUpdates(_ delta: WireTasksDelta? = nil) {
        guard var snapshot = hostTasks else { tasks = nil; return }
        for update in taskUpdates { update.apply(to: &snapshot) }
        let store = tasks ?? HostTasks()
        // Optimistic changes can hide or modify rows in the incoming delta.
        store.update(snapshot, delta: taskUpdates.isEmpty ? delta : nil)
        if tasks == nil { tasks = store }
    }

    private(set) var gitStatuses: [GitScope: [GitRepositoryStatus]] = [:]
    private(set) var commands: [UUID: [WireCommand]] = [:]
    /// What followed commands printed, by command. Kept after they're no longer
    /// followed, until the host sends them again.
    private(set) var commandOutputs: [UUID: WireCommandOutput] = [:]
    /// What followed agent background sessions printed, by session ID, while followed.
    private(set) var backgroundSessionOutputs: [String: WireCommandOutput] = [:]
    /// Entries of followed folders, by their `.directory` topic.
    private(set) var directories: [HostTopic: [FileEntry]] = [:]
    /// The host's remote access, while its own Mac UI follows it.
    private(set) var remoteAccess: WireRemoteAccess?
    /// Bumped each time a followed file changes on the host, by its `.file` topic.
    private(set) var fileRevisions: [HostTopic: Int] = [:]
    /// The skills each task's agent can use, as the host last listed them
    /// for its composer, so the skill menu opens with them at once and
    /// prompts can tint them.
    var listedSkills: [SkillScope: [AgentSkill]] = [:]
    let conversations = ConversationStore()
    private let transcriptPages = KeyedState<TranscriptPages>()
    /// Why a followed conversation couldn't be loaded, by task.
    private(set) var transcriptErrors: [String: String] = [:]
    /// New tasks opened on this device, by draft ID. One stays after its first
    /// prompt until the task list shows the task the host created for it.
    var drafts: [String: TaskDraft] = [:]

    @ObservationIgnored weak var connections: HostConnections?

    /// Connects to the Mac's own host or the demo's; nil for a paired host.
    @ObservationIgnored private let loopback: (@MainActor () -> any HostConnection)?
    @ObservationIgnored private var connectingRoute: Route?
    /// Set after the local network failed, until the host is found there again.
    @ObservationIgnored private var skipsLocalNetwork = false
    /// A direct connection authenticating alongside the one through the relay,
    /// which it replaces once it's in.
    @ObservationIgnored private var upgrade: (any HostConnection)?
    @ObservationIgnored private var authentication: Authentication
    @ObservationIgnored private var connection: (any HostConnection)?
    /// The relay channel under `connection`, which can wait for the host to come online.
    @ObservationIgnored private weak var relayChannel: RelayClientChannel?
    @ObservationIgnored private var activity = ClientActivity(isActive: false, taskID: nil)
    /// How many callers follow each topic. Every client always follows a host's tasks.
    @ObservationIgnored private var topicCounts: [HostTopic: Int] = [.tasks: 1]
    @ObservationIgnored private var icons: [String: Data] = [:]
    /// The checkouts this device shows, by project. See `scope(for:)`.
    @ObservationIgnored var scopes: [UUID: ProjectScope] = [:]
    /// Pages and images agents showed, kept so scrolling back past one doesn't fetch it again.
    @ObservationIgnored private let media = HostMediaCache()
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var failedAttempts = 0
    @ObservationIgnored private let localName: String
    @ObservationIgnored private let localIcon: HostIcon
    @ObservationIgnored private var observers: [UUID: AsyncStream<HostClientChange>.Continuation] = [:]

    /// The Mac's own host.
    init(
        localID: String,
        name: String,
        icon: HostIcon = .default,
        connection: @escaping @MainActor () -> any HostConnection
    ) {
        id = localID
        isLocal = true
        isDemo = false
        localName = name
        localIcon = icon
        loopback = connection
        authentication = .none
        takeBackUnsentPrompts()
    }

    /// The demo's host. Apart from not being paired, it's one like any other
    /// that isn't this Mac's own.
    init(demoID: String, name: String, icon: HostIcon, connection: @escaping @MainActor () -> any HostConnection) {
        id = demoID
        isLocal = false
        isDemo = true
        localName = name
        localIcon = icon
        loopback = connection
        authentication = .none
        takeBackUnsentPrompts()
    }

    /// A host reached through the relay.
    init(paired host: PairedHost, authentication: Authentication) {
        id = host.id
        isLocal = false
        isDemo = false
        pairedHost = host
        localName = host.hostName
        localIcon = host.hostIcon
        loopback = nil
        self.authentication = authentication
        takeBackUnsentPrompts()
    }

    /// A prompt the host didn't take goes back to its task's composer to edit.
    private func takeBackUnsentPrompts() {
        conversations.onReturn = { [weak self] prompt, taskID in
            guard let self else { return }
            connections?.delegate?.host(self, didGiveBack: prompt, to: taskID)
        }
    }

    var name: String { hello?.hostName ?? pairedHost?.hostName ?? localName }
    var icon: HostIcon { hello?.hostIcon ?? pairedHost?.hostIcon ?? localIcon }
    var isConnected: Bool { state == .connected }
    /// Whether the relay is holding a connection until the host comes online.
    private var isWaitingForHost: Bool {
        if case .offline = state { connection != nil } else { false }
    }
    var isPairing: Bool { if case .pair = authentication { true } else { false } }
    /// Whether the host speaks a newer protocol than this app.
    var needsAppUpdate: Bool { (hello?.protocolVersion ?? 0) > HostProtocol.version }

    // MARK: - Connection

    /// Connects, and keeps reconnecting while the host can't be reached.
    func start() {
        connect()
    }

    /// Tries the host again now instead of waiting out the retry delay.
    func retryNow() {
        guard !isConnected else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        failedAttempts = 0
        // A connection waiting at the relay may have died unnoticed, as while
        // the app was suspended.
        if isWaitingForHost { stop() }
        connect()
    }

    func stop() {
        reconnectTask?.cancel()
        reconnectTask = nil
        upgrade?.close()
        upgrade = nil
        connection?.close()
        connection = nil
        route = nil
    }

    /// The host's own Mac connects to it straight; a paired host directly when
    /// it's on the local network, else through the relay.
    private func makeConnection() -> any HostConnection {
        relayChannel = nil
        if let loopback {
            connectingRoute = nil
            return loopback()
        }
        guard let pairedHost else { preconditionFailure("A remote host is always paired") }
        if !skipsLocalNetwork, let endpoint = connections?.localEndpoint(for: id) {
            connectingRoute = .localNetwork
            return RemoteHostConnection(host: pairedHost, over: FramedChannel(endpoint: endpoint))
        }
        connectingRoute = .relay
        // A paired host that's offline is waited for at the relay; pairing fails instead.
        let relay = RelayClientChannel(hostID: id, waitsForHost: !isPairing)
        relay.onHostOffline = { [weak self, weak relay] in
            guard let self, let relay, self.relayChannel === relay else { return }
            self.hostIsOffline()
        }
        relayChannel = relay
        return RemoteHostConnection(host: pairedHost, over: relay)
    }

    /// The relay holds the connection until the host comes online, so this
    /// client shows it offline without retrying.
    private func hostIsOffline() {
        ClientLog.info("Waiting for \(name) to come online")
        state = .offline("Offline")
    }

    /// The host appeared on or left the local network. A connection through the
    /// relay moves to the local network as soon as the host is found there.
    func localNetworkChanged() {
        skipsLocalNetwork = false
        guard !isLocal, !isPairing, connections?.isOnLocalNetwork(id) == true, route != .localNetwork else { return }
        if isConnected {
            upgradeToLocalNetwork()
        } else if connection == nil || connectingRoute != .localNetwork {
            stop()
            connect()
        }
    }

    /// Moves a connection through the relay onto the local network without
    /// dropping it: a direct connection authenticates alongside, then takes
    /// over. If it can't, the relay carries on until the host is found nearby
    /// again, as after the network changes or the app returns to the foreground.
    private func upgradeToLocalNetwork() {
        guard route == .relay, upgrade == nil, !skipsLocalNetwork, case .token(let token) = authentication, let pairedHost,
              let device = connections?.credentials.device, let endpoint = connections?.localEndpoint(for: id) else { return }
        let candidate = RemoteHostConnection(host: pairedHost, over: FramedChannel(endpoint: endpoint))
        upgrade = candidate
        candidate.onEvent = { [weak self, weak candidate] event in
            guard let self, self.connection === candidate else { return }
            self.apply(event)
        }
        candidate.onReady = { [weak self, weak candidate] in
            guard let self, let candidate, self.upgrade === candidate else { return }
            Task {
                do {
                    let reply = try await candidate.request(.authenticate(token: token, deviceID: device.id), key: nil)
                    if case .failed(let message) = reply { throw HostClientError.rejected(message) }
                    self.adopt(candidate)
                } catch {
                    self.upgradeFailed(candidate, reason: error.localizedDescription)
                }
            }
        }
        candidate.onClose = { [weak self, weak candidate] reason in
            guard let self, let candidate else { return }
            if self.upgrade === candidate {
                self.upgradeFailed(candidate, reason: reason)
            } else if self.connection === candidate {
                self.connectionDidClose(reason)
            }
        }
        candidate.start()
    }

    private func adopt(_ candidate: any HostConnection) {
        guard upgrade === candidate else { return }
        upgrade = nil
        // The host closes the relay connection too, now that this device is in again.
        connection?.close()
        connection = candidate
        connectingRoute = .localNetwork
        ClientLog.info("Moved \(name) onto the local network")
        didAuthenticate()
    }

    private func upgradeFailed(_ candidate: any HostConnection, reason: String?) {
        guard upgrade === candidate else { return }
        upgrade = nil
        candidate.close()
        skipsLocalNetwork = true
        ClientLog.info("Couldn’t reach \(name) on the local network: \(reason ?? "closed")")
        // The relay connection closed while this was tried.
        if connection == nil { connectionDidClose(nil) }
    }

    private func connect() {
        guard connection == nil, reconnectTask == nil else { return }
        // Nothing to try without a network; the connections retry once there is one.
        if loopback == nil, connections?.hasNetwork == false {
            let reason = "No network connection"
            if isPairing { connections?.pairingFailed(self, message: reason) } else { state = .offline(reason) }
            return
        }
        state = .connecting
        let connection = makeConnection()
        self.connection = connection
        connection.onEvent = { [weak self, weak connection] event in
            guard let self, self.connection === connection else { return }
            self.apply(event)
        }
        connection.onReady = { [weak self, weak connection] in
            guard let self, self.connection === connection else { return }
            Task { await self.authenticate() }
        }
        connection.onClose = { [weak self, weak connection] reason in
            guard let self, self.connection === connection else { return }
            self.connectionDidClose(reason)
        }
        connection.start()
    }

    private func authenticate() async {
        guard let authenticating = connection else { return }
        do {
            switch authentication {
            case .none:
                break
            case .pair(let secret):
                guard let credentials = connections?.credentials else { throw HostClientError.notConnected }
                let reply = try await authenticating.request(.pair(secret: secret, device: credentials.device), key: nil)
                if case .failed(let message) = reply { throw HostClientError.rejected(message) }
                guard case .paired(let token) = reply else { throw HostClientError.unexpectedReply }
                if let pairedHost { try credentials.save(pairedHost, token: token) }
                authentication = .token(token)
                connections?.didPair(self)
            case .token(var token):
                guard let credentials = connections?.credentials, let pairedHost else { throw HostClientError.notConnected }
                let deviceID = credentials.device.id
                var reply = try await authenticating.request(.authenticate(token: token, deviceID: deviceID), key: nil)
                // Re-pairing invalidated one of the two old tokens. Only the host knows which.
                if let legacy = credentials.legacyToken(for: pairedHost) {
                    if case .failed = reply, legacy != token {
                        token = legacy
                        reply = try await authenticating.request(.authenticate(token: token, deviceID: deviceID), key: nil)
                    }
                    guard connection === authenticating else { return }
                    if case .done = reply {
                        authentication = .token(token)
                        try? credentials.saveToken(token, for: pairedHost)
                    }
                }
                if case .failed(let message) = reply { throw HostClientError.rejected(message) }
            }
            guard connection === authenticating else { return }
            ClientLog.info("Connected to \(name)")
            didAuthenticate()
            // Found nearby while connecting through the relay, as during pairing.
            upgradeToLocalNetwork()
        } catch {
            guard connection === authenticating else { return }
            switch (authentication, error) {
            case (.pair, _):
                stop()
                connections?.pairingFailed(self, message: error.localizedDescription)
            case (.token, HostClientError.rejected(let message)):
                // The host revoked this device; staying paired would retry forever.
                stop()
                state = .offline(message)
                notify(.revoked(message))
                connections?.forget(self, reason: message)
            default:
                connectionDidClose(error.localizedDescription)
            }
        }
    }

    /// The connection in use is in; requests can follow.
    private func didAuthenticate() {
        route = connectingRoute
        state = .connected
        failedAttempts = 0
        if activity.isActive || activity.taskID != nil { send(.activity(activity)) }
        connections?.delegate?.hostDidConnect(self)
        for topic in topicCounts.keys { subscribe(topic) }
    }

    private func connectionDidClose(_ reason: String?) {
        connection = nil
        route = nil
        // The host closes the relay connection as a direct one authenticates,
        // which may be heard first; that one takes over once it's in.
        if upgrade != nil { return }
        let reason = reason ?? "Connection lost"
        ClientLog.info("Lost \(name): \(reason)")
        // A host found on the local network but not reachable there is tried
        // through the relay straight away.
        if connectingRoute == .localNetwork {
            skipsLocalNetwork = true
            connect()
            return
        }
        if isPairing {
            connections?.pairingFailed(self, message: reason)
            return
        }
        state = .offline(reason)
        guard connections?.hasNetwork != false else { return }
        // Back off while the host stays unreachable, up to half a minute between tries.
        failedAttempts += 1
        // This Mac's own is back within moments, as after moving to a new version.
        let delay = isLocal ? Duration.milliseconds(min(250 * failedAttempts, 3000)) : .seconds(min(2 << min(failedAttempts - 1, 4), 30))
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.reconnectTask = nil
            self?.connect()
        }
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
        if topicCounts[topic] == 1 {
            if case .transcript(let id) = topic {
                if transcriptPages[id] == nil { transcriptPages[id] = TranscriptPages() }
                transcriptPages[id]?.visit = UUID()
            }
            if isConnected { subscribe(topic) }
        }
        await Task.waitUntilCancelled()
        let remaining = (topicCounts[topic] ?? 1) - 1
        topicCounts[topic] = remaining > 0 ? remaining : nil
        if remaining <= 0, case .transcript(let id) = topic, let pages = transcriptPages[id] {
            let messages = conversations.transcripts[id]
            let latest = pages.close(messages ?? [])
            if let messages, messages.count != latest.count {
                conversations.transcripts[id] = latest
                conversations.reconcile(taskID: id)
            }
        }
        if remaining <= 0, case .backgroundSessionOutput(_, let sessionID) = topic {
            backgroundSessionOutputs[sessionID] = nil
        }
        if remaining <= 0, isConnected {
            Task {
                guard (topicCounts[topic] ?? 0) <= 0 else { return }
                try? await request(.unsubscribe(topic))
            }
        }
    }

    /// Subscribes again, which has the host reload what it can.
    func reload(_ topic: HostTopic) {
        if case .transcript(let taskID) = topic { transcriptErrors[taskID] = nil }
        if isConnected { subscribe(topic) }
    }

    private func subscribe(_ topic: HostTopic) {
        Task {
            guard (topicCounts[topic] ?? 0) > 0 else { return }
            guard case .transcript(let id) = topic, let pages = transcriptPages[id] else {
                _ = try? await request(.subscribe(topic))
                return
            }
            let subscription = pages.subscribe()
            transcriptErrors[id] = nil
            do {
                let paging = isLocal || (hello?.protocolVersion ?? 0) >= HostProtocol.transcriptPagingVersion
                _ = try await request(paging ? .followTranscript(taskID: id, subscription: subscription) : .subscribe(topic))
            } catch {
                guard pages.subscription == subscription.id, isConnected else { return }
                transcriptErrors[id] = error.localizedDescription
            }
        }
    }

    func isRefreshingTranscript(in taskID: String) -> Bool {
        // Connection progress is shared by all the chats on this host.
        guard isConnected, let pages = transcriptPages[taskID], pages.visit != nil, transcriptErrors[taskID] == nil else { return false }
        return pages.refreshing
    }

    func transcriptVisit(in taskID: String) -> UUID? { transcriptPages[taskID]?.visit }
    func hasEarlierMessages(in taskID: String) -> Bool { transcriptPages[taskID]?.hasEarlier == true }
    func isLoadingEarlierMessages(in taskID: String) -> Bool { transcriptPages[taskID]?.loadingEarlier == true }

    func canLoadEarlierMessages(in taskID: String) -> Bool {
        isConnected && transcriptPages[taskID]?.canLoadEarlier == true
    }

    func loadEarlierMessages(in taskID: String) async {
        guard let pages = transcriptPages[taskID], canLoadEarlierMessages(in: taskID) else { return }
        if let legacy = pages.legacy {
            conversations.transcripts[taskID] = pages.legacyPage(legacy, earlier: true)
            conversations.reconcile(taskID: taskID)
            return
        }
        guard let subscription = pages.subscription else { return }
        pages.loadingEarlier = true
        defer { if pages.subscription == subscription { pages.loadingEarlier = false } }
        do {
            _ = try await request(.earlierTranscript(taskID: taskID, subscription: subscription))
        } catch {
            guard pages.subscription == subscription, !Task.isCancelled, isConnected else { return }
            actionError = error.localizedDescription
        }
    }

    func applyLegacyTranscript(_ messages: [TranscriptMessage], in taskID: String) {
        guard let pages = transcriptPages[taskID], topicCounts[.transcript(taskID: taskID)] != nil else { return }
        transcriptErrors[taskID] = nil
        conversations.transcripts[taskID] = pages.legacyPage(messages)
        conversations.reconcile(taskID: taskID)
    }

    // MARK: - Changes

    /// Every change of connection state and every event the host sends, each
    /// after this client has applied it, until the stream is dropped.
    func changes() -> AsyncStream<HostClientChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: HostClientChange.self)
        let id = UUID()
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.observers[id] = nil }
        }
        return stream
    }

    private func notify(_ change: HostClientChange) {
        for observer in observers.values { observer.yield(change) }
    }

    // MARK: - Requests

    /// Sends a request and returns the host's reply, throwing when the host
    /// declines it. A `key` makes repeating the same change safe: the host
    /// performs it once and answers a repeat with the first success, so one
    /// whose connection dropped before the reply goes again once reconnected.
    /// A host that restarted in between has forgotten the key and performs it again.
    func request(_ request: HostRequest, key: UUID? = nil) async throws -> HostReply {
        if let reply = performDraftRequest(request) {
            if case .failed(let message) = reply { throw HostClientError.rejected(message) }
            return reply
        }
        guard let connection, isConnected else { throw HostClientError.notConnected }
        let update = OptimisticTaskUpdate(request)
        if let update { taskUpdates.append(update) }
        defer {
            if let update { taskUpdates.removeAll { $0.id == update.id } }
        }
        let reply: HostReply
        do {
            reply = try await connection.request(request, key: key)
        } catch HostClientError.disconnected where key != nil {
            await waitUntilConnected(seconds: 20)
            try Task.checkCancellation()
            guard let connection = self.connection, isConnected else { throw HostClientError.disconnected }
            reply = try await connection.request(request, key: key)
        }
        switch reply {
        case .failed(let message): throw HostClientError.rejected(message)
        case .unknown: throw HostClientError.unexpectedReply
        default: return reply
        }
    }

    /// Sends a request whose only result is success, reporting failures as `actionError`.
    func send(_ request: HostRequest) {
        if let reply = performDraftRequest(request) {
            if case .failed(let message) = reply { actionError = message }
            return
        }
        Task { await perform(request) }
    }

    @discardableResult
    func perform(_ request: HostRequest) async -> HostReply? {
        do {
            return try await self.request(request)
        } catch is CancellationError {
            return nil
        } catch HostClientError.notConnected where request.isAutomatic {
            return nil
        } catch HostClientError.disconnected where request.isAutomatic {
            return nil
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    func usage(of provider: AgentProvider) async throws -> AgentUsageSnapshot {
        guard case .agentUsage(let snapshot) = try await request(.agentUsage(provider)) else {
            throw HostClientError.unexpectedReply
        }
        return snapshot
    }

    func git(_ operation: GitOperation, in repository: URL, workspace workspaceID: UUID) async throws -> GitReply {
        guard case .git(let reply) = try await request(.git(workspaceID: workspaceID, repository: repository, operation: operation)) else {
            throw HostClientError.unexpectedReply
        }
        return reply
    }

    func files(_ request: FileRequest, in workspaceID: UUID) async throws -> FileReply {
        guard case .files(let reply) = try await self.request(.files(workspaceID: workspaceID, request: request)) else {
            throw HostClientError.unexpectedReply
        }
        return reply
    }

    // MARK: - Lookup

    func workspace(_ id: UUID?) -> WireWorkspace? {
        tasks?.workspaces.first { $0.id == id }
    }

    func task(_ id: String) -> WireTask? {
        tasks?.task(id)
    }

    /// The models a provider's tasks can switch to, as the host lists them.
    func models(for provider: AgentProvider) -> [AgentModel] {
        tasks?.providers.first { $0.provider == provider }?.models ?? []
    }

    var availableProviders: [AgentProvider] {
        tasks?.providers.filter(\.isAvailable).map(\.provider) ?? []
    }

    /// A custom project icon, fetched once and cached for the session.
    func icon(forKey key: String) async -> Data? {
        if let data = icons[key] { return data }
        guard case .icon(let data) = try? await request(.icon(key: key)) else { return nil }
        icons[key] = data
        return data
    }

    /// A page an agent showed in a task's transcript, or nil if the host can't provide it.
    func page(taskID: String, key: String) async -> String? {
        let data = await media.value(for: "page/\(taskID)/\(key)") { [weak self] in
            guard case .page(let html) = await self?.fetchMedia(.page(taskID: taskID, key: key)) else { return nil }
            return Data(html.utf8)
        }
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    /// An image an agent showed in a task's transcript, by the path it wrote,
    /// scaled to fit `maxPixelSize`, or nil if the host can't provide it.
    func image(taskID: String, path: String, maxPixelSize: Int, pageKey: String? = nil, size: CGSize? = nil) async -> Data? {
        let scope = pageKey.map { "page:\($0)" } ?? "transcript"
        let pixels = size.map { "\($0.width)x\($0.height)" } ?? ""
        return await media.value(for: "image/\(taskID)/\(scope)/\(maxPixelSize)/\(pixels)/\(path)") { [weak self] in
            guard case .image(let data) = await self?.fetchMedia(.image(taskID: taskID, path: path, maxPixelSize: maxPixelSize, pageKey: pageKey)) else { return nil }
            return data
        }
    }

    /// Part of an original media file an agent showed in a task's transcript,
    /// by the path it wrote, for streaming it. Never cached.
    func mediaRange(taskID: String, path: String, offset: Int64, length: Int) async throws -> MediaRange {
        let reply = try await requestMedia(.mediaRange(taskID: taskID, path: path, offset: offset, length: length))
        guard case .mediaRange(let data, let totalLength, let contentType) = reply else { throw HostClientError.unexpectedReply }
        return MediaRange(data: data, totalLength: totalLength, contentType: contentType)
    }

    /// An image attached to a prompt in a task's transcript as it was sent,
    /// scaled to fit `maxPixelSize`, or nil if the host can't provide it.
    func promptImage(taskID: String, messageID: String, index: Int, maxPixelSize: Int) async -> Data? {
        let messageID = conversations.providerMessageID(for: messageID, in: taskID)
        return await media.value(for: "prompt-image/\(taskID)/\(maxPixelSize)/\(messageID)/\(index)") { [weak self] in
            let request = HostRequest.promptImage(taskID: taskID, messageID: messageID, index: index, maxPixelSize: maxPixelSize)
            guard case .image(let data) = await self?.fetchMedia(request) else { return nil }
            return data
        }
    }

    /// An image of a draft in a project's scratchpad, scaled to fit
    /// `maxPixelSize`, or nil if the host can't provide it.
    func scratchpadImage(key: String, maxPixelSize: Int) async -> Data? {
        await media.value(for: "scratchpad-image/\(maxPixelSize)/\(key)") { [weak self] in
            guard case .image(let data) = await self?.fetchMedia(.scratchpadImage(key: key, maxPixelSize: maxPixelSize)) else { return nil }
            return data
        }
    }

    /// `requestMedia`, with any failure as nil.
    private func fetchMedia(_ request: HostRequest) async -> HostReply? {
        try? await requestMedia(request)
    }

    /// A chat asks for its media as soon as it shows, which can be while its
    /// host is still connecting or while a direct connection takes over from
    /// the relay, so a request that couldn't reach the host waits to try once more.
    private func requestMedia(_ request: HostRequest) async throws -> HostReply {
        do {
            return try await self.request(request)
        } catch HostClientError.notConnected, HostClientError.disconnected {
            await waitUntilConnected(seconds: 20)
            return try await self.request(request)
        }
    }

    /// Waits for the connection, giving up after `seconds` of the app running:
    /// time suspended in the background counts as one second, so an app
    /// coming back still has the time to reconnect.
    private func waitUntilConnected(seconds: Int) async {
        guard !isConnected else { return }
        let changes = changes()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await change in changes {
                    if case .state(.connected) = change { return }
                }
            }
            group.addTask {
                for _ in 0..<seconds where !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: - Events

    private func apply(_ event: HostEvent) {
        switch event {
        case .hello(let hello):
            self.hello = hello
            if var host = pairedHost, host.hostName != hello.hostName || host.hostIcon != hello.hostIcon {
                host.hostName = hello.hostName
                host.hostIcon = hello.hostIcon
                pairedHost = host
                if !isPairing { connections?.credentials.update(host) }
            }
        case .tasks(let snapshot):
            let previous = hostTasks
            hostTasks = snapshot
            applyTaskUpdates()
            tasksDidChange(from: previous)
            connections?.delegate?.hostDidUpdateTasks(self, isFullSnapshot: true)
        case .tasksChanged(let delta):
            guard var snapshot = hostTasks else { return }
            let previous = snapshot
            snapshot.apply(delta)
            hostTasks = snapshot
            applyTaskUpdates(delta)
            tasksDidChange(from: previous)
            connections?.delegate?.hostDidUpdateTasks(self, isFullSnapshot: false)
        case .transcript(let taskID, let messages):
            applyLegacyTranscript(messages, in: taskID)
        case .transcriptChanged(let taskID, let delta):
            guard var messages = transcriptPages[taskID]?.legacy else { return }
            messages.apply(delta)
            applyLegacyTranscript(messages, in: taskID)
        case .transcriptUpdate(let taskID, let update):
            guard let pages = transcriptPages[taskID], pages.subscription == update.subscription else { return }
            var messages = conversations.transcripts[taskID] ?? []
            guard pages.apply(update, to: &messages) else { return reload(.transcript(taskID: taskID)) }
            transcriptErrors[taskID] = nil
            if case .current = update.change { break }
            conversations.transcripts[taskID] = messages
            conversations.reconcile(taskID: taskID)
        case .transcriptUnavailable(let taskID, let message):
            transcriptErrors[taskID] = message
        case .git(let scope, let repositories):
            gitStatuses[scope] = repositories
        case .commands(let workspaceID, let commands):
            self.commands[workspaceID] = commands
        case .commandOutput(let workspaceID, let commandID, let output):
            let topic = HostTopic.commandOutput(workspaceID: workspaceID, commandID: commandID)
            guard (topicCounts[topic] ?? 0) > 0 else { return }
            // A change that doesn't follow what this client has needs the whole output again.
            guard let complete = output.applying(to: commandOutputs[commandID]) else { return reload(topic) }
            commandOutputs[commandID] = complete
        case .backgroundSessionOutput(let workspaceID, let sessionID, let output):
            let topic = HostTopic.backgroundSessionOutput(workspaceID: workspaceID, sessionID: sessionID)
            guard (topicCounts[topic] ?? 0) > 0 else { return }
            guard let complete = output.applying(to: backgroundSessionOutputs[sessionID]) else { return reload(topic) }
            backgroundSessionOutputs[sessionID] = complete
        case .directory(let workspaceID, let path, let entries):
            directories[.directory(workspaceID: workspaceID, path: path)] = entries
        case .fileChanged(let workspaceID, let path):
            fileRevisions[.file(workspaceID: workspaceID, path: path), default: 0] += 1
        case .remoteAccess(let remoteAccess):
            self.remoteAccess = remoteAccess
        case .unknown:
            break
        }
        notify(.event(event))
    }

    private func tasksDidChange(from previous: WireTasksSnapshot?) {
        dropListedDrafts()
        followQueuedPrompts(from: previous)
        for taskID in Set(conversations.tasksAwaitingAgent.keys).union(conversations.pendingPrompts.keys) {
            if let status = task(taskID)?.status {
                let previousStatus = previous?.tasks.first { $0.id == taskID }?.status
                conversations.noteStatus(status, previous: previousStatus, for: taskID)
            } else if draftTask(taskID) == nil {
                conversations.tasksAwaitingAgent[taskID] = nil
            }
        }
    }

    /// A queued prompt the host starts sending carries on as a prompt on its
    /// way, in the same row; one it puts back shows as queued again.
    private func followQueuedPrompts(from previous: WireTasksSnapshot?) {
        let wasQueued = Dictionary(
            (previous?.tasks ?? []).compactMap { task in task.queuedPrompt.map { (task.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        let wasSending = wasQueued.filter(\.value.isSending)
        for task in hostTasks?.tasks ?? [] {
            if let queued = task.queuedPrompt, !queued.isSending, queued != wasQueued[task.id] {
                conversations.noteQueued(in: task.id)
            }
            // Another agent's shows as relayed from it once the transcript has it.
            if let queued = task.queuedPrompt, queued.isSending, !queued.isFromAgent {
                // Once: the transcript may show it before the host stops saying it's sending.
                guard wasSending[task.id]?.id != queued.id else { continue }
                conversations.adopt(queued, in: task.id) { [weak self] in self?.task(task.id)?.status }
            } else if let sent = wasSending[task.id], task.queuedPrompt?.id == sent.id {
                conversations.dropAdopted(sent.id, in: task.id)
            }
        }
    }

    /// Shows the task's queued prompt on its way if the host is already
    /// sending it, as when it started to just as this device asked for it.
    func followQueuedPrompt(in taskID: String) {
        guard let queued = task(taskID)?.queuedPrompt, queued.isSending, !queued.isFromAgent else { return }
        conversations.adopt(queued, in: taskID) { [weak self] in self?.task(taskID)?.status }
    }
}

/// Something that happened to a host's connection, as `HostClient.changes()` reports it.
nonisolated enum HostClientChange: Sendable {
    case state(HostClient.State)
    case event(HostEvent)
    /// The host no longer accepts this device, which has forgotten it.
    case revoked(String)
}

private extension HostRequest {
    /// Connection and view bookkeeping can race suspension or route changes.
    /// Losing that connection isn't a failed user action.
    var isAutomatic: Bool {
        switch self {
        case .activity, .registerPush, .subscribe, .unsubscribe, .task(_, .viewed): true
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
