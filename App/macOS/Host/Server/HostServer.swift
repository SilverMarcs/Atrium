import Foundation
import Observation
import SystemConfiguration

/// Connects the native windows and paired devices to T3 and this Mac's OS services.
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
            hostIdentityDidChange()
            localListener.updateName(hostName)
        }
    }

    /// The icon this host advertises for itself.
    private(set) var hostIcon: HostIcon {
        didSet {
            guard hostIcon != oldValue else { return }
            UserDefaults.standard.set(hostIcon.rawValue, forKey: Self.hostIconKey)
            hostIdentityDidChange()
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
            homeDirectory: homeDirectory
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

    @ObservationIgnored private let workspaces: WorkspaceStore
    let t3: T3Backend
    let browsers: AgentBrowsers
    @ObservationIgnored private var feeds: [HostTopic: any TopicFeed] = [:]
    @ObservationIgnored private var connections: [UUID: ServerConnection] = [:]
    @ObservationIgnored private var listener: RelayListener?
    /// Phones pushed an alert since Atrium last came to the front anywhere.
    @ObservationIgnored private var alertedDevices: Set<UUID> = []
    @ObservationIgnored private let localListener = LocalListener()
    @ObservationIgnored private var awakeActivity: (any NSObjectProtocol)?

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
        let backend = T3Backend(store: store)
        t3 = backend
        browsers = AgentBrowsers(backend: backend)
        isRemoteAccessEnabled = UserDefaults.standard.bool(forKey: Self.remoteAccessKey)
        NotificationRouting.shared.onCameToFront = { [weak self] device in self?.clearAlerts(except: device) }
        t3.onAttention = { [weak self] task, body in
            self?.alert(id: task.id, title: task.title, projectName: task.projectName, body: body,
                        workspace: task.workspaceID.flatMap { self?.workspace($0) })
        }
        t3.browsers = browsers
        t3.connect()
        if isRemoteAccessEnabled { startRemoteAccess() }
    }

    // MARK: - Connections

    /// Connects this Mac's own UI, delivering events straight to it.
    func connectLocally(onEvent: @escaping (HostEvent) -> Void) -> ServerConnection {
        let connection = ServerConnection(isLocal: true, send: onEvent)
        connections[connection.id] = connection
        connection.sendHello(hello)
        return connection
    }

    func disconnect(_ connection: ServerConnection) {
        NotificationRouting.shared.remove(connectionID: connection.id)
        connection.tunnel?.stop()
        connections[connection.id] = nil
        pruneFeeds()
        updateConnectedDevices()
    }

    /// Revokes a device and disconnects it if it's online.
    func forgetDevice(_ id: UUID) {
        guard let device = pairing.devices.first(where: { $0.id == id }) else { return }
        pairing.remove(device)
        revoke(device.sessionID)
        for connection in connections.values where connection.device?.id == id {
            connection.close()
        }
    }

    private func revoke(_ sessionID: String) {
        Task { try? await t3.server?.revoke(sessionID) }
    }

    /// Takes a client's connection, which authenticates as a paired device.
    private func accept(_ channel: any HostChannel) {
        // The connection owns its channel; the channel only refers back weakly.
        let connection = ServerConnection(isLocal: false, send: { event in
            guard let data = try? HostCodec.encode(ServerFrame.event(event)) else { return }
            channel.send(data)
        }, close: { channel.close() })
        connections[connection.id] = connection
        channel.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            connection.sendHello(self.hello)
        }
        channel.onMessage = { [weak self, weak channel, weak connection] data in
            guard let self, let channel, let connection else { return }
            if T3Frame.matches(data) {
                guard connection.isAuthenticated, let tunnel = connection.tunnel else {
                    channel.close()
                    return
                }
                tunnel.receive(data)
                return
            }
            guard let frame = try? HostCodec.decode(ClientFrame.self, from: data), frame.version == HostProtocol.version else {
                channel.close()
                return
            }
            Task {
                let reply = await self.handle(frame.request, from: connection)
                if connection.tunnel == nil, let origin = self.t3.origin, let environmentID = self.t3.environmentID, connection.isAuthenticated {
                    let token: String?
                    switch (frame.request, reply) {
                    case (.authenticate(let bearer, _), .done), (.pair, .paired(let bearer)): token = bearer
                    default: token = nil
                    }
                    if let token {
                        connection.tunnel = T3Tunnel(origin: origin, token: token, environmentID: environmentID, channel: channel)
                    }
                }
                guard let data = try? HostCodec.encode(ServerFrame.reply(id: frame.id, reply: reply)) else { return }
                channel.send(data)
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
        // alerts.
        for other in connections.values where other !== connection && other.device?.id == device.id && other.reportsActivity {
            NotificationRouting.shared.remove(connectionID: other.id)
            other.close()
        }
        connection.authenticated(as: device)
        updateConnectedDevices()
    }

    private func updateConnectedDevices() {
        var seen = Set<UUID>()
        connectedDevices = connections.values.compactMap(\.device).filter { seen.insert($0.id).inserted }
    }

    /// Broadcasts this host's updated name and icon to every connected client.
    private func hostIdentityDidChange() {
        let hello = self.hello
        for connection in connections.values where connection.isAuthenticated {
            connection.sendHello(hello)
        }
    }

    // MARK: - Requests

    func handle(_ request: HostRequest, from connection: ServerConnection) async -> HostReply {
        switch request {
        case .pair(let secret, let device):
            guard !connection.isAuthenticated, pairing.consume(secret: secret) else {
                return .failed(message: "That pairing link has expired. Use the current one from Diffs Settings on \(hostName).")
            }
            guard let server = t3.server else { return .failed(message: t3.failure ?? t3.status) }
            let token, sessionID: String
            do { (token, sessionID) = try await server.pairCompanion(name: device.name) }
            catch { return .failed(message: error.localizedDescription) }
            guard connections[connection.id] === connection, !connection.isAuthenticated else {
                revoke(sessionID)
                return .failed(message: "Connection closed during pairing.")
            }
            if pairing.devices.contains(where: { $0.id == device.id }) { forgetDevice(device.id) }
            pairing.admit(device, token: token, sessionID: sessionID)
            authenticate(connection, as: device)
            return .paired(token: token)
        case .authenticate(let token, let deviceID):
            guard !connection.isAuthenticated, let paired = pairing.authenticate(token: token, deviceID: deviceID) else {
                return .failed(message: "This device is no longer paired with \(hostName). Pair it again from Diffs Settings there.")
            }
            guard let origin = t3.origin, t3.version != nil else {
                return .reconnect
            }
            guard let valid = await T3Tunnel.valid(origin: origin, token: token, sessionID: paired.sessionID) else { return .reconnect }
            guard valid,
                  connections[connection.id] === connection, !connection.isAuthenticated,
                  pairing.devices.contains(where: { $0.sessionID == paired.sessionID }) else {
                return .failed(message: "This T3 session expired. Pair this device again.")
            }
            authenticate(connection, as: ClientDevice(id: paired.id, name: paired.name, kind: paired.kind ?? .app))
            return .done
        default:
            guard connection.isAuthenticated else { return .failed(message: "Pair with this host first.") }
            if !connection.isLocal { NotificationRouting.shared.used(connectionID: connection.id) }
        }
        switch request {
        case .addWorkspace(let paths):
            guard connection.isLocal else { return .hostOnly }
            guard let paths = WorkspaceService.folders(paths), let first = paths.first else { return .missingProject }
            if let existing = workspaces.workspaces.first(where: { $0.directory == first }) {
                return .workspace(id: existing.id)
            }
            return await t3.send(HostRequest.addWorkspace(paths: paths))
        case .workspace(let id, .setFolders(let paths)):
            guard connection.isLocal else { return .hostOnly }
            guard let paths = WorkspaceService.folders(paths), !paths.isEmpty else { return .missingProject }
            return await t3.send(HostRequest.workspace(id: id, action: .setFolders(paths)))
        case .workspace(_, .remove):
            guard connection.isLocal else { return .hostOnly }
            return await t3.send(request)
        case .pair, .authenticate:
            return .done
        case .activity(let activity):
            connection.activity = activity
            if connection.isLocal {
                NotificationRouting.shared.macVisibleTasks = activity.visibleTasks
                t3.setActivity(activity)
            } else if let device = connection.device {
                NotificationRouting.shared.update(activity, deviceID: device.id, connectionID: connection.id)
            }
            return .done
        case .registerPush(let registration):
            if let id = connection.device?.id { pairing.registerPush(registration, forDevice: id) }
            return .done
        case .subscribe(let topic):
            if case .remoteAccess = topic, !connection.isLocal { return .hostOnly }
            guard let feed = feed(for: topic) else { return .failed(message: "That’s no longer available on this host.") }
            connection.subscribe(topic)
            if let current = feed.current { connection.deliver(current, for: topic) }
            feed.refresh()
            return .done
        case .unsubscribe(let topic):
            connection.unsubscribe(topic)
            pruneFeeds()
            return .done
        case .icon(let key):
            guard let url = workspaces.workspaces.first(where: { $0.customIconFilename == key })?.customIconURL,
                  let data = try? Data(contentsOf: url) else {
                return .failed(message: "That icon is no longer available.")
            }
            return .icon(data: data)
        case .image(let taskID, let path, let maxPixelSize):
            guard let url = await t3.mediaURL(path, taskID: taskID) else { return .missingMedia }
            return await MediaService.image(url, maxPixelSize: maxPixelSize)
        case .mediaRange(let taskID, let path, let offset, let length):
            guard let url = await t3.mediaURL(path, taskID: taskID) else { return .missingMedia }
            return await MediaService.range(url, offset: offset, length: length)
        case .scratchpadImage(let key, let maxPixelSize):
            guard workspaces.workspaces.contains(where: { $0.scratchpad.contains { $0.imageFiles.contains(key) } }),
                  let data = await TranscriptImage.display(at: ScratchpadEntry.directory.appending(path: key), maxPixelSize: maxPixelSize) else {
                return .failed(message: "That image is no longer available.")
            }
            return .image(data: data)
        case .workspace(let id, let action):
            guard let workspace = workspace(id) else { return .missingProject }
            return await WorkspaceService(workspaces: workspaces).perform(action, on: workspace, isLocal: connection.isLocal)
        case .command(let workspaceID, let commandID, let action):
            guard let workspace = workspace(workspaceID),
                  let command = workspace.commands.first(where: { $0.id == commandID }) else {
                return .failed(message: "That command is no longer available.")
            }
            return await WorkspaceService(workspaces: workspaces).perform(action, on: command, in: workspace)
        case .deleteWorktree(let workspaceID, let repository, let target):
            guard let workspace = workspace(workspaceID) else { return .missingProject }
            guard repository.isFileURL, target.isFileURL,
                  workspace.access.allows(repository), workspace.access.allows(target),
                  let checkout = GitCheckout(rootedAt: repository), let tree = GitCheckout(rootedAt: target),
                  tree.mainCheckoutURL == checkout.mainCheckoutURL,
                  let linked = tree.linkedWorktreeURL, linked != checkout.linkedWorktreeURL else {
                return .failed(message: "Select a different linked worktree in this repository.")
            }
            return await t3.send(T3Action.git(workspaceID: workspaceID, repository: repository, operation: .deleteWorktree(linked)))
        case .localFile(let workspaceID, let request):
            guard let workspace = workspace(workspaceID) else { return .missingProject }
            return await FileService.handle(request, in: workspace, isLocal: connection.isLocal, t3: t3)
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

    private func feed(for topic: HostTopic) -> (any TopicFeed)? {
        if let feed = feeds[topic] { return feed }
        let feed: any TopicFeed
        switch topic {
        case .git, .transcript:
            return nil
        case .workspaceMetadata:
            feed = WorkspaceMetadataFeed(store: workspaces)
        case .remoteAccess:
            feed = RemoteAccessFeed(server: self)
        case .commands(let workspaceID):
            guard let workspace = workspace(workspaceID) else { return nil }
            feed = CommandsFeed(workspace: workspace)
        case .commandOutput(let workspaceID, let commandID):
            guard let command = workspace(workspaceID)?.commands.first(where: { $0.id == commandID }) else { return nil }
            feed = CommandOutputFeed(workspaceID: workspaceID, command: command)
        case .directory(let workspaceID, let path):
            guard let workspace = workspace(workspaceID), workspace.access.allows(path) else { return nil }
            feed = DirectoryFeed(workspaceID: workspaceID, path: path, access: workspace.access)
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
            connection.deliver(event, for: topic)
        }
    }

    /// Stops feeds nobody follows anymore.
    private func pruneFeeds() {
        let followed = connections.values.filter(\.isAuthenticated).reduce(into: Set<HostTopic>()) { $0.formUnion($1.topics) }
        for (topic, feed) in feeds where !followed.contains(topic) {
            feed.stop()
            feeds[topic] = nil
        }
    }

    // MARK: - Remote access

    /// Opens the host to paired devices: on the local network, and through
    /// the relay from anywhere.
    private func startRemoteAccess() {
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

    private func alert(id: String, title: String, projectName: String, body: String, workspace: Workspace?) {
        let icon = ProjectNotificationIcon.pngData(at: workspace?.customIconURL)
        if NotificationRouting.shared.shouldNotifyMac(taskID: id) {
            NotificationRouting.shared.mac?.alert(
                taskID: id, title: title, projectName: projectName, body: body, projectIcon: icon)
        }
        guard let listener else { return }
        for device in pairing.devices {
            guard let push = device.push,
                  NotificationRouting.shared.shouldNotify(device.id, taskID: id) else { continue }
            listener.push(RelayPushAlert(
                token: push.token,
                environment: push.environment,
                title: projectName,
                subtitle: title,
                body: body,
                taskID: id,
                projectIcon: icon
            ))
            alertedDevices.insert(device.id)
        }
    }

    /// Atrium in front on one device means everything's been seen, so this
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
    static let missingMedia = HostReply.failed(message: "That attachment is no longer available.")
}
