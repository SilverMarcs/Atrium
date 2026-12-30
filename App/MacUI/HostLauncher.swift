import AppKit
import Observation
import OSLog
import ServiceManagement

/// Has launchd run the background host: at login, and whenever Diffs reaches
/// for it. The host ships inside Diffs, so there's nothing to install or pair,
/// or is the app itself when it was installed on its own. macOS lists it under
/// Login Items, where the user can turn it off.
@MainActor
@Observable
final class HostLauncher {
    enum Problem: Equatable {
        /// Turned off in System Settings → General → Login Items.
        case needsApproval
        /// This copy of Diffs has no host in it, and there's none on its own.
        case notInstalled
        case failed(String)

        var title: String {
            self == .notInstalled ? "Background Host Not Installed" : "Background Host Can’t Run"
        }

        var advice: String {
            switch self {
            case .needsApproval: "Turn on \(HostLauncher.appName) in Login Items & Extensions."
            case .notInstalled: "Download the background host to run agents on this Mac."
            case .failed(let message): message
            }
        }
    }

    /// GitHub's link to the newest release's host on its own.
    static let downloadURL = URL(string: "https://github.com/SilverMarcs/Diffs/releases/latest/download/DiffsHost.dmg")!
    private static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Diffs"
    /// The host this app brings, or is.
    private static let hostURL = HostProgram.isCurrent ? Bundle.main.bundleURL : Bundle.main.bundleURL.appending(path: HostProgram.embeddedPath)
    /// Diffs from the App Store brings none, and uses one that was installed on its own.
    private static var bringsHost: Bool { FileManager.default.fileExists(atPath: hostURL.path) }

    private(set) var problem: Problem?
    @ObservationIgnored private let service = SMAppService.agent(plistName: HostLink.agentLabel + ".plist")
    @ObservationIgnored private var hasRepaired = false
    @ObservationIgnored private var hasOpenedHost = false
    @ObservationIgnored private var moving: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "Diffs", category: "Local")

    /// Makes sure launchd knows the host, and that it may run. It starts with
    /// the first message to it, unless it's up already.
    func prepare() async -> Bool {
        // Opening Diffs is what undoes Stop Everything.
        if HostLink.isStopped { HostLink.isStopped = false }
        await moving?.value
        #if DEBUG
        if DebugEnvironment.pass(), let host = HostProgram.running.first {
            host.terminate()
            try? await Task.sleep(for: .seconds(1))
        }
        #endif
        guard Self.bringsHost else { return await prepareInstalledHost() }
        guard !Self.runsFromTemporaryPlace else {
            problem = .failed("Move \(Self.appName) to your Applications folder, then open it again.")
            return false
        }
        // Diffs leaves one that still runs alone, and moves it once it's idle.
        if service.status == .enabled, HostProgram.isGone, HostProgram.isCurrent || HostProgram.running.isEmpty {
            await unregister()
        }
        if service.status == .notRegistered || service.status == .notFound {
            do { try service.register() } catch {
                logger.error("Couldn't register the host: \(error.localizedDescription, privacy: .public)")
                // Reported below when it's the user's approval that's missing.
                if service.status != .requiresApproval, service.status != .enabled {
                    problem = .failed(error.localizedDescription)
                    return false
                }
            }
        }
        problem = service.status == .requiresApproval ? .needsApproval : nil
        return problem == nil
    }

    /// launchd knows a host that was installed on its own already, but it stays
    /// stopped after Stop Everything, which this app can't undo from its
    /// sandbox. Opening the host does.
    private func prepareInstalledHost() async -> Bool {
        guard let host = HostProgram.onThisMac else {
            problem = .notInstalled
            return false
        }
        problem = nil
        guard !hasOpenedHost, HostProgram.running.isEmpty else { return true }
        // One that restarts is back within moments.
        try? await Task.sleep(for: .seconds(1))
        guard !hasOpenedHost, HostProgram.running.isEmpty else { return true }
        hasOpenedHost = true
        logger.notice("The host doesn't run; opening it")
        let configuration = NSWorkspace.OpenConfiguration()
        // It shares Diffs' bundle identifier, so macOS takes it for running already.
        configuration.createsNewApplicationInstance = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: host, configuration: configuration)
        } catch {
            logger.error("Couldn't open the host: \(error.localizedDescription, privacy: .public)")
        }
        return true
    }

    /// The host didn't answer. If it isn't running at all, launchd may be
    /// looking for it where Diffs was before it moved: has it look here.
    func repair() async {
        guard !hasRepaired, service.status == .enabled, HostProgram.running.isEmpty else { return }
        hasRepaired = true
        logger.notice("The host doesn't start; registering it again")
        await unregister()
        _ = await prepare()
    }

    /// The host runs from another copy of Diffs, such as the download this one
    /// was copied from, or was installed on its own: has launchd run this
    /// one's instead. Once is enough, so two copies open together don't take
    /// turns. Call it while the host is idle.
    func moveHostHere() {
        guard moving == nil, Self.bringsHost,
              let host = HostProgram.running.first?.bundleURL?.standardizedFileURL.path,
              !host.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/") else { return }
        logger.notice("The host runs from \(host, privacy: .public); moving it to this copy")
        moving = Task { await unregister() }
    }

    private func unregister() async {
        try? await service.unregister()
        HostProgram.forget()
        // launchd refuses a registration right behind its removal.
        try? await Task.sleep(for: .seconds(1))
    }

    /// The host is up, which clears whatever was wrong.
    func hostAnswered() {
        problem = nil
        hasRepaired = false
        hasOpenedHost = false
        if !Self.bringsHost, let host = HostProgram.running.first?.bundleURL { HostProgram.record(host) }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Ends a host that doesn't answer. `forceTerminate` leaves one that's stuck.
    static func killHost() {
        for host in HostProgram.running { kill(host.processIdentifier, SIGKILL) }
    }

    /// A disk image or a quarantined download, whose path is gone later.
    private static var runsFromTemporaryPlace: Bool {
        let bundle = Bundle.main.bundleURL
        if bundle.path.contains("/AppTranslocation/") { return true }
        return (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }
}
