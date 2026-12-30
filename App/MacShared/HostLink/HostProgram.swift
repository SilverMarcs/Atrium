import AppKit

/// The background host as a program on this Mac. Diffs brings one inside it.
/// A Mac without Diffs, such as one only used from a phone, can have the host
/// as an app of its own instead. Either way it has the same identifier, and so
/// the same data, permissions and launch agent.
nonisolated enum HostProgram {
    /// Where Diffs keeps the one it brings.
    static let embeddedPath = "Contents/Helpers/DiffsHost.app"
    private static let executableName = "DiffsHost"

    /// This process is a host, or was opened as one.
    static var isCurrent: Bool { isHost(Bundle.main.executableURL) }

    /// Every program with Diffs' identifier is Diffs or a host.
    static func isHost(_ app: NSRunningApplication) -> Bool { isHost(app.executableURL) }

    static func isHost(at bundle: URL) -> Bool { isHost(Bundle(url: bundle)?.executableURL) }

    private static func isHost(_ executable: URL?) -> Bool { executable?.lastPathComponent == executableName }

    static func isEmbedded(_ bundle: URL) -> Bool { bundle.standardizedFileURL.path.hasSuffix("/" + embeddedPath) }

    /// Hosts running now, this process aside.
    static var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: HostLink.bundleIdentifier)
            .filter { isHost($0) && !$0.isTerminated && $0.processIdentifier != getpid() }
    }

    // MARK: - The one launchd runs

    private static let pathKey = "host.path"

    /// Every host that starts says that it's the one now. Diffs from the App
    /// Store doesn't see that from its sandbox, and notes which one answered.
    static func record(_ bundle: URL) {
        UserDefaults.standard.set(bundle.standardizedFileURL.path, forKey: pathKey)
    }

    /// launchd doesn't know it any more.
    static func forget() { UserDefaults.standard.removeObject(forKey: pathKey) }

    /// The host that ran last, which is the one launchd knows. Nil if there
    /// was none, or it's gone since.
    static var installed: URL? {
        recorded.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// Any host on this Mac, for a Diffs that brings none. The sandbox only
    /// lets it look into apps in the Applications folder.
    static var onThisMac: URL? {
        if let known = running.first?.bundleURL ?? installed { return known }
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: HostLink.bundleIdentifier)
            .flatMap { [$0, $0.appending(path: embeddedPath)] }
            .first { isHost(at: $0) }
    }

    /// launchd still looks for a host where it isn't any more, such as in a Diffs that was removed.
    static var isGone: Bool { recorded != nil && installed == nil }

    private static var recorded: URL? { UserDefaults.standard.string(forKey: pathKey).map { URL(filePath: $0) } }
}
