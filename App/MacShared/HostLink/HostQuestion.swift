import AppKit

/// What's asked before the host stops or restarts, whether from Diffs or from
/// the menu bar, naming what that would end.
@MainActor
enum HostQuestion {
    /// Shown with the question instead of the running program's own icon.
    static var icon: NSImage?

    /// What starts the host again, which brings the other devices back.
    static var opener = "Diffs"

    static func stopEverything(_ status: HostStatus?) -> Bool {
        let running = (status?.interruptible ?? []) + (status?.resumable ?? [])
        let consequence = "Your other devices can’t connect until you open \(opener) again."
        return ask(
            "Stop everything and quit?",
            detail: running.isEmpty ? consequence : "This stops \(list(running)). \(consequence)",
            button: "Stop and Quit", isDestructive: !running.isEmpty)
    }

    /// Asks only when a restart would cut something off.
    static func restart(_ status: HostStatus?) -> Bool {
        guard let work = status?.interruptible, !work.isEmpty else { return true }
        return ask(
            "Restart the background host?", detail: "This ends \(list(work)). Other agents carry on.",
            button: "Restart", isDestructive: true)
    }

    private static func ask(_ question: String, detail: String, button: String, isDestructive: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = detail
        alert.alertStyle = .warning
        if let icon { alert.icon = icon }
        alert.addButton(withTitle: button).hasDestructiveAction = isDestructive
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func list(_ work: [String]) -> String {
        var seen: Set<String> = []
        let unique = work.filter { seen.insert($0).inserted }
        let shown = unique.count > 4 ? unique.prefix(3) + ["\(unique.count - 3) more"] : unique[...]
        return Array(shown).formatted(.list(type: .and))
    }
}
