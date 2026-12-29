import AppKit
import OSLog

/// The background host: the only part of Diffs that runs agents, touches
/// projects and serves clients. launchd starts it at login, whenever an app
/// reaches for it and again if it crashes; it has no Dock icon, only an
/// item in the menu bar.
@main
enum HostMain {
    static let logger = Logger(subsystem: "Diffs", category: "Host")

    /// Diffs itself, which the host ships inside.
    static var appURL: URL { Bundle.main.bundleURL.appending(path: "../../..").standardizedFileURL }

    /// Opens Diffs, at what an alert is about if there's one.
    static func openDiffs(at target: AlertTarget? = nil) async {
        let isOpen = NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier)
            .contains { $0.bundleURL?.standardizedFileURL == appURL && !$0.isTerminated }
        let configuration = NSWorkspace.OpenConfiguration()
        // It shares the host's bundle identifier, so macOS takes it for running already.
        configuration.createsNewApplicationInstance = !isOpen
        do {
            if let url = target?.url {
                try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
            } else {
                try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            }
        } catch {
            logger.error("Couldn't open Diffs: \(error.localizedDescription, privacy: .public)")
        }
    }

    @MainActor static func main() {
        #if DEBUG
        DebugEnvironment.adopt()
        #endif
        let app = NSApplication.shared
        // Not `.prohibited`: browser pages need windows, and popups show them.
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
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = Self.editMenu
        alerts.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == HostLink.agentLabel else { return openDiffs() }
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
            HostMain.logger.notice("Started \(lifecycle.version, privacy: .public)")
        }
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

    /// Opened like an app, as macOS may for a click on an alert: only the
    /// host launchd runs can be reached, and what's meant is Diffs.
    private func openDiffs() {
        HostMain.logger.notice("Not started by launchd; opening Diffs instead")
        Task {
            await HostMain.openDiffs()
            exit(EXIT_SUCCESS)
        }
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

    /// Told by having no host inside. An app that never brings one, such as
    /// from the App Store, would need telling apart.
    static var isOlderDiffsRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier).contains { app in
            guard app.processIdentifier != getpid(), !app.isTerminated, let bundle = app.bundleURL,
                  bundle.lastPathComponent != "DiffsHost.app" else { return false }
            return !FileManager.default.fileExists(atPath: bundle.appending(path: "Contents/Helpers/DiffsHost.app").path)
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

    /// Never shown, but it's what gives a popup window ⌘C, ⌘V and ⌘W.
    private static var editMenu: NSMenu {
        let menu = NSMenu()
        for (title, action, key) in [
            ("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"),
            ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a"), ("Close", #selector(NSWindow.performClose(_:)), "w"),
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        let item = NSMenuItem()
        item.submenu = menu
        let main = NSMenu()
        main.addItem(item)
        return main
    }
}
