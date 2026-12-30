import AppKit
import OSLog

/// The background host: the only part of Diffs that runs agents, touches
/// projects and serves clients. launchd starts it at login, whenever an app
/// reaches for it and again if it crashes; it has no Dock icon, only an
/// item in the menu bar.
enum HostMain {
    static let logger = Logger(subsystem: "Diffs", category: "Host")
    /// Set before anything runs.
    @MainActor private(set) static var package: (any HostPackage)!

    /// Opens Diffs, at a `diffs://` link if there's one. Without Diffs, the
    /// host's own window is all there is to show.
    @MainActor static func openDiffs(at url: URL? = nil) async {
        guard let appURL = package.diffsURL else { return package.showSettings() }
        let isOpen = NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier)
            .contains { $0.bundleURL?.standardizedFileURL == appURL && !$0.isTerminated }
        let configuration = NSWorkspace.OpenConfiguration()
        // It shares the host's bundle identifier, so macOS takes it for running already.
        configuration.createsNewApplicationInstance = !isOpen
        do {
            if let url {
                try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
            } else {
                try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            }
        } catch {
            logger.error("Couldn't open Diffs: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor static func run(_ package: any HostPackage) {
        self.package = package
        #if DEBUG
        DebugEnvironment.adopt()
        #endif
        let app = NSApplication.shared
        // Not `.prohibited`: browser pages need windows.
        app.setActivationPolicy(.accessory)
        let delegate = HostDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class HostDelegate: NSObject, NSApplicationDelegate {
    private let alerts = AlertCenter()
    private var lifecycle: HostLifecycle?
    private var clients: LocalClients?
    private var menuBarItem: MenuBarItem?
    /// Held for as long as the process lives.
    private let lock = FileLock(HostStorage.directory.appending(path: "host.lock"))

    func applicationWillFinishLaunching(_ notification: Notification) {
        alerts.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == HostLink.agentLabel else {
            Task {
                await HostMain.package.open()
                exit(EXIT_SUCCESS)
            }
            return
        }
        Self.exitIfStopped()
        Self.raiseOpenFileLimit()
        Task {
            await waitForOnlyHost()
            Self.exitIfStopped()
            await loadIdentity()
            let server = HostServer()
            let lifecycle = HostLifecycle(server: server)
            let clients = LocalClients(server: server, lifecycle: lifecycle, alerts: alerts)
            let menuBarItem = MenuBarItem(server: server, lifecycle: lifecycle) { clients.publish(.quit) }
            self.lifecycle = lifecycle
            self.clients = clients
            self.menuBarItem = menuBarItem
            lifecycle.start()
            clients.start()
            menuBarItem.start()
            HostProgram.record(Bundle.main.bundleURL)
            HostMain.package.started(server, lifecycle)
            HostMain.logger.notice("Started \(lifecycle.version, privacy: .public)")
        }
    }

    /// Opened again while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        HostMain.package.showSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let lifecycle else { return .terminateNow }
        // As at logout: what's there is saved on the way out.
        lifecycle.exit(EX_TEMPFAIL)
        return .terminateLater
    }

    /// Stopped until the user opens Diffs, which clears this first.
    private static func exitIfStopped() {
        guard HostLink.isStopped else { return }
        HostMain.logger.notice("Stopped by the user; not starting")
        exit(EXIT_SUCCESS)
    }

    /// Two hosts would answer the same phones, send the same queued prompts
    /// and write over each other's files, so a host waits until it's the only
    /// one: for the one before it to finish, and for a version of Diffs from
    /// before the host was separate, which is a host itself, to quit.
    private func waitForOnlyHost() async {
        var isWaiting = false
        while !lock.take() || Self.isOlderDiffsRunning {
            if !isWaiting { HostMain.logger.notice("Waiting for another host to quit") }
            isWaiting = true
            lock.release()
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Until 1.4, Diffs was the host itself. Having none inside doesn't tell:
    /// Diffs from the App Store brings none either.
    static var isOlderDiffsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier).contains { app in
            guard !HostProgram.isHost(app), !app.isTerminated, let bundle = app.bundleURL,
                  let info = NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist")),
                  let version = info["CFBundleShortVersionString"] as? String else { return false }
            return version.compare("1.4", options: .numeric) == .orderedAscending
        }
    }

    /// Right after login the Keychain can take a moment. If it stays
    /// unreadable, launchd starts the host again shortly.
    private func loadIdentity() async {
        for attempt in 1...10 {
            do { return try HostIdentity.load() } catch {
                HostMain.logger.error("Couldn't read the host's identity: \(error.localizedDescription, privacy: .public)")
                if attempt == 10 { exit(EX_TEMPFAIL) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Lifts launchd's default of 256 open files: the host's connections,
    /// file watchers and Git processes' pipes together can need more.
    private static func raiseOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let target = min(limit.rlim_max, rlim_t(OPEN_MAX))
        guard limit.rlim_cur < target else { return }
        limit.rlim_cur = target
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}
