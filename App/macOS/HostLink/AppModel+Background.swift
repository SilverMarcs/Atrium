import AppKit

extension AppModel {
    /// Ends every agent, command and recording, then the host itself, which
    /// stays stopped, also after the next login, until Diffs opens again.
    func stopEverything() async {
        // First of all, so nothing starts the host again meanwhile.
        HostLink.isStopped = true
        let isStopping = await mac.isTaken(.stopEverything)
        localHost?.stop()
        // It saves and stops by itself from here. One that doesn't answer is ended.
        if !isStopping { HostLauncher.killHost() }
    }

    /// Asks first, naming what would end.
    func confirmStopEverything() {
        guard HostQuestion.stopEverything(mac.status) else { return }
        Task {
            await stopEverything()
            quitStopped()
        }
    }

    /// Quits once everything was stopped, without connecting again first,
    /// which would start the host.
    func quitStopped() {
        localHost?.stop()
        AppDelegate.quitsAtOnce = true
        // A sheet left open would keep the app from quitting.
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        NSApp.terminate(nil)
    }

    /// Restarts the host, asking first when that would cut something off.
    func restartHost() {
        guard HostQuestion.restart(mac.status) else { return }
        Task {
            // launchd starts one that was ended again.
            if await !mac.isTaken(.restartHost) { HostLauncher.killHost() }
        }
    }
}
