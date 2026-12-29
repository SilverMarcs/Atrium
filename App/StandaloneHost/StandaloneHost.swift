import AppKit
import OSLog
import Sparkle
import UserNotifications

/// The host as an app of its own, for a Mac that's only used from other
/// devices. A Diffs installed later takes over with the one it brings. Opening it registers it with
/// launchd; the host launchd then runs shows its window and updates itself.
@main
final class StandaloneHost: HostPackage {
    static func main() { HostMain.run(StandaloneHost()) }

    let hasSettings = true
    private var window: HostWindow?
    private var updater: UpdaterManager?
    private static let hasOpenedKey = "host.hasOpenedSettings"

    var diffsURL: URL? {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: HostLink.bundleIdentifier).first { !HostProgram.isHost(at: $0) }
    }

    // MARK: - Opened by the user

    func open() async {
        if !HostProgram.isGone, let host = HostProgram.installed ?? HostProgram.running.first?.bundleURL, HostProgram.isEmbedded(host) {
            tell("Diffs is already on this Mac", detail: "It comes with the background host, so you don’t need this app.")
            return
        }
        let launcher = HostLauncher()
        if await launcher.prepare() {
            if await Self.askHostToShowSettings() { return }
            // launchd may not know it after all.
            await launcher.repair()
            if launcher.problem == nil, await Self.askHostToShowSettings() { return }
        }
        guard let problem = launcher.problem else {
            tell("The background host doesn’t answer", detail: "Restart your Mac, then open \(Self.name) again.")
            return
        }
        if tell(problem.title, detail: problem.advice, action: problem == .needsApproval ? "Open System Settings" : nil) {
            launcher.openSystemSettings()
        }
    }

    /// Also has launchd start the host, if it doesn't run yet.
    private static func askHostToShowSettings() async -> Bool {
        let channel = LinkChannel()
        defer { channel.close() }
        return await withCheckedContinuation { continuation in
            // Resumed once, on the channel's queue.
            nonisolated(unsafe) var waiting: CheckedContinuation<Bool, Never>? = continuation
            @Sendable func finish(_ hasAnswered: Bool) {
                waiting?.resume(returning: hasAnswered)
                waiting = nil
            }
            channel.onData = { data, taken in
                taken()
                if case .reply = try? HostCodec.decode(ServerLinkFrame.self, from: data, binary: true) { finish(true) }
            }
            channel.onClose = { finish(false) }
            channel.start()
            channel.queue.async {
                guard let request = try? HostCodec.encode(ClientLinkFrame.mac(id: 1, request: .showHostSettings), binary: true) else { return finish(false) }
                channel.send(request)
            }
            channel.queue.asyncAfter(deadline: .now() + 15) { finish(false) }
        }
    }

    @discardableResult
    private func tell(_ title: String, detail: String, action: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        if let action { alert.addButton(withTitle: action) }
        alert.addButton(withTitle: action == nil ? "OK" : "Not Now")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn && action != nil
    }

    // MARK: - Run by launchd

    func started(_ server: HostServer, _ lifecycle: HostLifecycle) {
        HostQuestion.opener = Self.name
        window = HostWindow(server: server)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        updater = UpdaterManager(delegate: HostUpdateDelegate(lifecycle: lifecycle))
        // Turned on in Login Items rather than opened again, it still needs setting up.
        if !UserDefaults.standard.bool(forKey: Self.hasOpenedKey) { showSettings() }
    }

    func showSettings() {
        UserDefaults.standard.set(true, forKey: Self.hasOpenedKey)
        window?.show()
    }

    func checkForUpdates() {
        NSApp.activate()
        updater?.checkForUpdates()
    }

    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Diffs Host"
}

/// Installs updates by itself once nothing would be cut off: often nobody's at this Mac.
private nonisolated final class HostUpdateDelegate: UpdateChannelDelegate {
    private let lifecycle: HostLifecycle

    init(lifecycle: HostLifecycle) {
        self.lifecycle = lifecycle
    }

    /// Downloaded by itself. Sparkle puts it in place once the host ends.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        MainActor.assumeIsolated { lifecycle.updateWhenFree() }
        return false
    }

    /// Asked for by the user, and installed the same way: launchd starts the
    /// host again, where Sparkle would open it like an app.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        MainActor.assumeIsolated { lifecycle.updateWhenFree() }
        return false
    }
}
