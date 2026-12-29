import Foundation
import OSLog

/// The host Diffs ships inside.
@main
final class EmbeddedHost: HostPackage {
    static func main() { HostMain.run(EmbeddedHost()) }

    let diffsURL: URL? = Bundle.main.bundleURL.appending(path: "../../..").standardizedFileURL
    let hasSettings = false

    /// What's meant is Diffs.
    func open() async {
        HostMain.logger.notice("Not started by launchd; opening Diffs instead")
        await HostMain.openDiffs()
    }

    func started(_ server: HostServer, _ lifecycle: HostLifecycle) {}
    func showSettings() {}
    func checkForUpdates() { Task { await HostMain.openDiffs(at: HostLink.checkForUpdatesURL) } }
}
