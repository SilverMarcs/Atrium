import Foundation

/// How the host was installed, which decides what it opens and updates: the
/// one inside Diffs leaves both to Diffs, one on its own has to do them itself.
@MainActor
protocol HostPackage: AnyObject {
    /// Diffs, if this Mac has it.
    var diffsURL: URL? { get }
    /// The host has a window of its own for its settings.
    var hasSettings: Bool { get }
    /// Opened like an app, by the user or by macOS for a click on an alert.
    /// Only the host launchd runs can be reached, so this one ends after it.
    func open() async
    /// This is the host launchd runs, and it's up.
    func started(_ server: HostServer, _ lifecycle: HostLifecycle)
    func showSettings()
    func checkForUpdates()
}
