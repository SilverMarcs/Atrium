import AppKit
import Observation
import OSLog
import ServiceManagement

/// Has launchd run the background host: at login, and whenever Diffs reaches
/// for it. The host ships inside the app, so there's nothing to install or
/// pair; macOS lists it under Login Items, where the user can turn it off.
@MainActor
@Observable
final class HostLauncher {
    enum Problem: Equatable {
        /// Turned off in System Settings → General → Login Items.
        case needsApproval
        /// This copy of Diffs has no host in it, and none is running.
        case notInstalled
        case failed(String)

        var title: String {
            self == .notInstalled ? "Background Host Not Installed" : "Background Host Can’t Run"
        }

        var advice: String {
            switch self {
            case .needsApproval: "Turn on Diffs in Login Items & Extensions."
            case .notInstalled: "Download the background host to run agents on this Mac."
            case .failed(let message): message
            }
        }
    }

    /// GitHub's link to the newest release's download, which the host comes in.
    static let downloadURL = URL(string: "https://github.com/SilverMarcs/Atrium/releases/latest/download/Diffs.dmg")!
    private static let hostURL = Bundle.main.bundleURL.appending(path: "Contents/Helpers/DiffsHost.app")

    private(set) var problem: Problem?
    @ObservationIgnored private let service = SMAppService.agent(plistName: HostLink.agentLabel + ".plist")
    @ObservationIgnored private var hasRepaired = false
    @ObservationIgnored private var moving: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "Diffs", category: "Local")

    /// Makes sure launchd knows the host, and that it may run. It starts with
    /// the first message to it, unless it's up already.
    func prepare() async -> Bool {
        // Opening Diffs is what undoes Stop Everything.
        if HostLink.isStopped { HostLink.isStopped = false }
        await moving?.value
        #if DEBUG
        if DebugEnvironment.pass(), let host = Self.runningHost {
            host.terminate()
            try? await Task.sleep(for: .seconds(1))
        }
        #endif
        guard FileManager.default.fileExists(atPath: Self.hostURL.path) else {
            // One installed on its own runs by itself.
            problem = Self.runningHost == nil ? .notInstalled : nil
            return problem == nil
        }
        guard !Self.runsFromTemporaryPlace else {
            problem = .failed("Move Diffs to your Applications folder, then open it again.")
            return false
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

    /// The host didn't answer. If it isn't running at all, launchd may be
    /// looking for it where Diffs was before it moved: has it look here.
    func repair() async {
        guard !hasRepaired, service.status == .enabled, Self.runningHost == nil else { return }
        hasRepaired = true
        logger.notice("The host doesn't start; registering it again")
        try? await service.unregister()
        // launchd refuses a registration right behind its removal.
        try? await Task.sleep(for: .seconds(1))
        _ = await prepare()
    }

    /// The host runs from another copy of Diffs, such as the download this one
    /// was copied from: has launchd run this one's instead. Once is enough, so
    /// two copies open together don't take turns. Call it while the host is idle.
    func moveHostHere() {
        guard moving == nil, FileManager.default.fileExists(atPath: Self.hostURL.path), let host = Self.runningHost?.bundleURL?.standardizedFileURL.path,
              !host.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/") else { return }
        logger.notice("The host runs from \(host, privacy: .public); moving it to this copy")
        moving = Task {
            try? await service.unregister()
            // launchd refuses a registration right behind its removal.
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// The host is up, which clears whatever was wrong.
    func hostAnswered() {
        problem = nil
        hasRepaired = false
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    static var runningHost: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier)
            .first { $0.bundleURL?.lastPathComponent == "DiffsHost.app" && !$0.isTerminated }
    }

    /// Ends a host that doesn't answer. `forceTerminate` leaves one that's stuck.
    static func killHost() {
        if let host = runningHost { kill(host.processIdentifier, SIGKILL) }
    }

    /// A disk image or a quarantined download, whose path is gone later.
    private static var runsFromTemporaryPlace: Bool {
        let bundle = Bundle.main.bundleURL
        if bundle.path.contains("/AppTranslocation/") { return true }
        return (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }
}
