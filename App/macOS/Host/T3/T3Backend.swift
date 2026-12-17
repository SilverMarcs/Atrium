import Foundation
import Observation

/// Publishes the local WebKit client’s live state to the Mac UI.
@MainActor @Observable
final class T3Backend {
    private(set) var status = "Starting T3 Code…"
    private(set) var failure: String?
    private(set) var version: String?
    private(set) var origin: URL?
    private(set) var environmentID: String?
    @ObservationIgnored var onAttention: ((WireTask, String) -> Void)?
    @ObservationIgnored weak var browsers: AgentBrowsers?
    private var state = WireTasksSnapshot(tasks: [], workspaces: [], providers: [], snoozePresets: [])
    private let store: WorkspaceStore
    @ObservationIgnored private var client: T3LocalClient?
    @ObservationIgnored private var session: T3Session?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    @ObservationIgnored var onEvent: ((T3Event) -> Void)?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var retry: Task<Void, Never>?

    init(store: WorkspaceStore) {
        self.store = store
        store.terminalBackend = self
    }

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

    func connect() {
        guard client == nil, !stopped else { return }
        retry?.cancel()
        failure = nil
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
                    status: { [weak self] in self?.status = $0 },
                    output: session.receive,
                    failed: failed
                )
                session.awaitSnapshot()
            } catch { failed(error.localizedDescription) }
        }
    }

    private func disconnect(_ message: String? = nil) {
        guard let client else { return }
        self.client = nil
        startup?.cancel()
        startup = nil
        session?.stop()
        session = nil
        store.terminalDisconnected()
        let wasConnected = version != nil
        failure = message
        version = nil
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

    private func closeSettledBrowsers(_ tasks: [WireTask]) {
        let active = Set(tasks.filter { !$0.isSettled }.map(\.id))
        for task in state.tasks where !task.isSettled && !active.contains(task.id) {
            browsers?.close(task.id)
        }
    }

    private func receive(_ update: T3Update) {
        if let event = update.event {
            let first = version == nil && update.snapshot != nil
            switch event {
            case .tasks(let snapshot):
                version = update.version
                status = "Connected"
                origin = update.origin
                environmentID = update.environmentId
                failure = nil
                store.syncT3(snapshot.workspaces)
                if !first { closeSettledBrowsers(snapshot.tasks) }
                state = snapshot
            case .sidebar(let sidebar):
                closeSettledBrowsers(sidebar.tasks)
                state.apply(sidebar)
            default: break
            }
            onEvent?(event)
            if first { onEvent?(.runtimeReady) }
        }
        if let attention = update.attention, let task = state.tasks.first(where: { $0.id == attention.id }) {
            onAttention?(task, attention.body)
        }
        if let terminal = update.terminal { store.receive(terminal) }
        if let preview = update.preview { browsers?.receive(preview) }
    }

    func send(_ request: some Encodable, key: UUID? = nil) async -> HostReply {
        guard let session, version != nil else { return .failed(message: failure ?? status) }
        do { return try await session.call(request, key: key) }
        catch { return .failed(message: failure ?? error.localizedDescription) }
    }

    var server: T3Server? { version == nil ? nil : client?.server }

    // Reuse the validated paths across video ranges. A companion may be
    // looking at an earlier page that this Mac has never opened.
    private var media: (id: String, updatedAt: Date, paths: Set<String>)?

    private struct MediaLookup: Encodable {
        let taskID: String
        let history: Bool
    }

    func mediaURL(_ path: String, taskID: String) async -> URL? {
        guard let task = state.tasks.first(where: { $0.id == taskID }) else { return nil }
        let base = URL(filePath: task.path, directoryHint: .isDirectory)
        let url = URL(filePath: (path as NSString).expandingTildeInPath, relativeTo: base).standardizedFileURL
        if let media, media.id == taskID, media.updatedAt == task.updatedAt, media.paths.contains(path) {
            return url
        }

        // Fetch earlier or deferred content only when the current page can't
        // establish that the assistant actually referenced this exact path.
        for history in [false, true] {
            let request = MediaLookup(taskID: taskID, history: history)
            guard case .assistantMarkdown(let replies, let incomplete) = await send(["assistantMarkdown": request])
            else { return nil }
            let paths = await Self.referencedPaths(in: replies)
            if paths.contains(path) {
                media = (taskID, task.updatedAt, paths)
                return url
            }
            if !incomplete || Task.isCancelled { break }
        }
        return nil
    }

    @concurrent
    private static func referencedPaths(in replies: [String]) async -> Set<String> {
        Set(replies.flatMap { MediaSource.markdownImages(in: $0) }.compactMap { source in
            if case .host(let path) = MediaSource(source) { return path }
            return nil
        })
    }
}
