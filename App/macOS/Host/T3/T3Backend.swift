import Foundation
import Observation

/// Publishes the local WebKit client’s live state to the Mac UI.
@MainActor @Observable
final class T3Backend {
    private(set) var status = "Starting T3 Code…"
    private(set) var upgradeAvailable = false
    private(set) var failure: String?
    private(set) var version: String?
    private(set) var connectedSessionIDs: Set<String>?
    private(set) var origin: URL?
    private(set) var environmentID: String?
    @ObservationIgnored var onAttention: ((WireTask, String) -> Void)?
    private var state = WireTasksSnapshot(tasks: [], workspaces: [], providers: [], snoozePresets: [])
    @ObservationIgnored var onCommand: ((HostEvent) -> Void)?
    @ObservationIgnored private var client: T3LocalClient?
    @ObservationIgnored private var session: T3Session?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored var onEvent: ((T3Event) -> Void)?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var retry: Task<Void, Never>?

    /// Replay only a live session when the Mac UI attaches after startup.
    var snapshot: WireTasksSnapshot? { version == nil ? nil : state }

    func stop() {
        stopped = true
        retry?.cancel()
        disconnect()
    }

    func shutdown() async {
        stop()
        await cleanup?.value
    }

    @ObservationIgnored private var activity: ClientActivity?

    func setActivity(_ activity: ClientActivity) {
        self.activity = activity
        try? session?.observe(HostRequest.activity(activity), latestActivity: true)
    }

    func restart() {
        disconnect()
        connect()
    }

    func connect(upgrade: Bool = false) {
        guard client == nil, !stopped else { return }
        retry?.cancel()
        failure = nil
        upgradeAvailable = false
        status = "Starting T3 Code…"
        // Launch Services supplies a minimal PATH. Keep common provider install locations.
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        env["PATH"] = ([env["PATH"]].compactMap { $0 } + paths).joined(separator: ":")
        let local = T3LocalClient(home: HostStorage.directory.appending(path: "T3"), environment: env)
        client = local
        let failed: @MainActor (String) -> Void = { [weak self, weak local] message in
            guard let self, let local, self.client === local else { return }
            self.disconnect(message)
        }
        let session = T3Session(send: local.send, update: { [weak self] in self?.receive($0) }, failed: failed)
        self.session = session
        if let activity { setActivity(activity) }
        startup = Task { [weak self, cleanup] in
            await cleanup?.value
            do {
                try Task.checkCancellation()
                try await local.start(
                    upgrade: upgrade,
                    status: { [weak self] in self?.status = $0 },
                    output: session.receive,
                    failed: failed
                )
                session.awaitSnapshot()
            } catch {
                if self?.client === local { self?.upgradeAvailable = error is T3Server.UpgradeAvailable }
                failed(error.localizedDescription)
            }
        }
    }

    private func disconnect(_ message: String? = nil) {
        guard let client else { return }
        self.client = nil
        startup?.cancel()
        startup = nil
        session?.stop()
        session = nil
        let wasConnected = version != nil
        failure = message
        version = nil
        connectedSessionIDs = nil
        origin = nil
        environmentID = nil
        cleanup = Task { [cleanup] in
            await cleanup?.value
            await client.stop()
        }
        if wasConnected && !stopped {
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.connect()
            }
        }
    }

    private func receive(_ update: T3Update) {
        if let presence = update.presence { connectedSessionIDs = presence.connected }
        if update.reconnecting == true {
            version = nil
            connectedSessionIDs = nil
            status = "Reconnecting to T3 Code…"
        }
        if let event = update.event {
            let first = version == nil && update.snapshot != nil
            switch event {
            case .tasks(let snapshot):
                version = update.version
                status = "Connected"
                origin = update.origin
                environmentID = update.environmentId
                failure = nil
                state = snapshot
            case .sidebar(let sidebar):
                state.apply(sidebar)
            default: break
            }
            onEvent?(event)
            if first { onEvent?(.runtimeReady) }
        }
        if let attention = update.attention, let task = state.tasks.first(where: { $0.id == attention.id }) {
            onAttention?(task, attention.body)
        }
        if let event = update.commandEvent { onCommand?(event) }
    }

    func send(_ request: some Encodable, key: UUID? = nil) async -> HostReply {
        guard let session, version != nil else { return .failed(message: failure ?? status) }
        do { return try await session.call(request, key: key) }
        catch { return .failed(message: failure ?? error.localizedDescription) }
    }

    var server: T3Server? { version == nil ? nil : client?.server }
}
