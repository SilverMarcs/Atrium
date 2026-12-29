import Sparkle

nonisolated final class AppUpdateDelegate: UpdateChannelDelegate {
    /// The user already chose to install and relaunch. The background host
    /// carries on meanwhile, and moves to the new version once it's free.
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { AppDelegate.quitsAtOnce = true }
    }
}
