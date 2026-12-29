import AppKit
import Observation
import OSLog

/// How long the host runs: until the user stops it. It restarts itself to
/// move to a new version of Diffs, once nothing under way would be cut off,
/// and saves what's pending whenever it ends. launchd starts it again after a
/// crash or a restart, but not once it was stopped.
@MainActor
@Observable
final class HostLifecycle {
    /// What the host is doing that a restart would touch.
    struct Work: Equatable {
        /// Ends for good, such as a running command.
        var interruptible: [String] = []
        /// Carries on in its agent's own process, such as a Claude turn.
        var resumable: [String] = []
    }

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    /// A newer copy of Diffs took this one's place on disk.
    private(set) var isUpdatePending = false
    @ObservationIgnored private let server: HostServer
    @ObservationIgnored private let installed = InstalledHost()
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var signals: [any DispatchSourceSignal] = []
    @ObservationIgnored private var isExiting = false
    /// An update is downloaded, and goes in place as soon as this host ends.
    @ObservationIgnored private var hasDownloadedUpdate = false
    /// Drops every client, so what they send next waits for the next host.
    @ObservationIgnored var onExit: () -> Void = {}

    private static let checkInterval: Duration = .seconds(5)

    init(server: HostServer) {
        self.server = server
    }

    var status: HostStatus {
        let work = server.work
        return HostStatus(
            version: version, throttledAgentProcesses: server.agentLoad.count,
            isUpdatePending: isUpdatePending, interruptible: work.interruptible, resumable: work.resumable)
    }

    func start() {
        // launchd ends the host this way at logout, and doesn't start it
        // again then. Sent by anything else, the host comes back.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.exit(EX_TEMPFAIL) } }
            source.resume()
            signals.append(source)
        }
        watch = Task { [weak self] in await self?.followInstalledVersion() }
    }

    /// Moves to the version on disk once it's safe to.
    private func followInstalledVersion() async {
        var changedSince: ContinuousClock.Instant?
        var missingSince: ContinuousClock.Instant?
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.checkInterval)
            if HostDelegate.isOlderDiffsRunning {
                // It's a host itself. The next one waits for it to quit.
                HostMain.logger.notice("An older Diffs opened")
                return restart()
            }
            let now = ContinuousClock.now
            switch installed.check() {
            case .same:
                (changedSince, missingSince) = (nil, nil)
                if isUpdatePending != hasDownloadedUpdate { isUpdatePending = hasDownloadedUpdate }
                // The next host may start before the update is in place, and then moves to it itself.
                if hasDownloadedUpdate, isFree { return restart() }
                continue
            case .missing:
                // An update leaves a gap for a moment. Longer, and Diffs was removed.
                missingSince = missingSince ?? now
                if let missingSince, now - missingSince > .seconds(60), isFree {
                    HostMain.logger.notice("Diffs was removed; stopping")
                    return exit(EXIT_SUCCESS)
                }
                continue
            case .replaced:
                missingSince = nil
                changedSince = changedSince ?? now
            }
            // The copy may still be arriving.
            guard let changedSince, now - changedSince >= Self.checkInterval else { continue }
            if !isUpdatePending { isUpdatePending = true }
            if isFree { return restart() }
        }
    }

    /// A restart would cut nothing off. Agents that carry on by themselves don't count.
    private var isFree: Bool { !server.isBusy && server.work.interruptible.isEmpty }

    /// An update downloaded by the host itself waits for it to end.
    func updateWhenFree() {
        hasDownloadedUpdate = true
        isUpdatePending = true
    }

    /// Ends this host for launchd to start again, on the version on disk now.
    func restart() {
        HostMain.logger.notice("Restarting")
        exit(EX_TEMPFAIL)
    }

    /// Stops everything the host has going, then the host, which stays
    /// stopped, also after the next login, until the user opens Diffs.
    func stopEverything() async {
        HostLink.isStopped = true
        await server.stopEverything()
        exit(EXIT_SUCCESS)
    }

    /// Saves what's pending and ends the process. Agents that run in
    /// processes of their own carry on.
    func exit(_ status: Int32) {
        guard !isExiting else { return }
        isExiting = true
        watch?.cancel()
        onExit()
        server.close()
        server.simulators.keep(forNextHost: status != EXIT_SUCCESS)
        // What the integrations tidy up as an app quits.
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
        server.flushSaves()
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        Task {
            // Saves already scheduled for this turn of the main actor go first.
            try? await Task.sleep(for: .milliseconds(200))
            Darwin.exit(status)
        }
    }
}

/// The host's own program on disk, which an update replaces under it.
private struct InstalledHost {
    enum State { case same, replaced, missing }

    private struct Identity: Equatable {
        let file: UInt64
        let modified: timespec

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.file == rhs.file && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
        }
    }

    private let path = Bundle.main.executablePath ?? CommandLine.arguments[0]
    private let started: Identity?

    init() {
        // The file that runs, wherever it is by now: an update can take its
        // place on disk between launchd starting it and this.
        var running = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        started = proc_pidpath(getpid(), &running, UInt32(running.count)) > 0 ? Self.identity(at: String(cString: running)) : nil
    }

    func check() -> State {
        guard let now = Self.identity(at: path) else { return .missing }
        return now == started ? .same : .replaced
    }

    private static func identity(at path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(file: info.st_ino, modified: info.st_mtimespec)
    }
}
