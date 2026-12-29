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
        let running = (mac.status?.interruptible ?? []) + (mac.status?.resumable ?? [])
        let alert = NSAlert()
        alert.messageText = "Stop everything and quit?"
        alert.informativeText = running.isEmpty
            ? "Your other devices can’t connect until you open Diffs again."
            : "This stops \(HostWork.list(running)). Your other devices can’t connect until you open Diffs again."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Stop and Quit").hasDestructiveAction = !running.isEmpty
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            await stopEverything()
            AppDelegate.quitsAtOnce = true
            NSApp.terminate(nil)
        }
    }

    /// Restarts the host, asking first when that would cut something off.
    func restartHost() {
        let work = mac.status?.interruptible ?? []
        if !work.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Restart the background host?"
            alert.informativeText = "This ends \(HostWork.list(work)). Other agents carry on."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Restart").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        Task {
            // launchd starts one that was ended again.
            if await !mac.isTaken(.restartHost) { HostLauncher.killHost() }
        }
    }
}

/// What the host is doing, in words.
enum HostWork {
    static func list(_ work: [String]) -> String {
        var seen: Set<String> = []
        let unique = work.filter { seen.insert($0).inserted }
        let shown = unique.count > 4 ? unique.prefix(3) + ["\(unique.count - 3) more"] : unique[...]
        return Array(shown).formatted(.list(type: .and))
    }
}
