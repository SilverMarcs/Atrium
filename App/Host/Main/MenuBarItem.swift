import AppKit

/// Diffs in the menu bar for as long as the host runs, with the app open or
/// not: the chats at work, and ways to open Diffs, update it, restart the
/// host or stop it.
@MainActor
final class MenuBarItem: NSObject, NSMenuDelegate {
    private let server: HostServer
    private let lifecycle: HostLifecycle
    /// Has the app quit along with the host.
    private let quitApp: () -> Void
    private var package: any HostPackage { HostMain.package }
    private var item: NSStatusItem?
    private var watch: Task<Void, Never>?

    private static let shownChats = 5
    /// About as long as the menu's own longest item, so chats don't widen it.
    private static let titleLength = 24

    init(server: HostServer, lifecycle: HostLifecycle, quitApp: @escaping () -> Void) {
        self.server = server
        self.lifecycle = lifecycle
        self.quitApp = quitApp
    }

    /// Follows the switch in Settings → Background.
    func start() {
        let settings = server.integrationSettings
        watch = Task { [weak self] in
            for await isShown in Observations({ settings.isShownInMenuBar }) { self?.setShown(isShown) }
        }
    }

    private func setShown(_ isShown: Bool) {
        guard isShown != (item != nil) else { return }
        if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            return
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(resource: .menuBarIcon)
        item.button?.setAccessibilityLabel("Diffs")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let chats = server.workingChats
        menu.addItem(.sectionHeader(title: chats.isEmpty ? "No agents working" : "Working"))
        for chat in chats.prefix(Self.shownChats) {
            let title = chat.title.isEmpty ? "Untitled chat" : chat.title
            let shown = title.count > Self.titleLength ? title.prefix(Self.titleLength).trimmingCharacters(in: .whitespaces) + "…" : title
            // Only Diffs can show it.
            add(shown, package.diffsURL == nil ? nil : #selector(openChat), to: menu).representedObject = chat.id
        }
        if chats.count > Self.shownChats {
            add("\(chats.count - Self.shownChats) More…", package.diffsURL == nil ? nil : #selector(openDiffs), to: menu)
        }
        menu.addItem(.separator())
        if package.diffsURL != nil { add("Open Diffs", #selector(openDiffs), to: menu) }
        if package.hasSettings { add("Settings…", #selector(showSettings), to: menu) }
        add("Check for Updates…", #selector(checkForUpdates), to: menu)
        menu.addItem(.separator())
        let restart = add("Restart", #selector(restart), to: menu)
        if lifecycle.isUpdatePending { restart.subtitle = "Finishes updating Diffs" }
        add("Stop Everything and Quit…", #selector(stopEverything), to: menu)
    }

    @discardableResult
    private func add(_ title: String, _ action: Selector?, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func openDiffs() { Task { await HostMain.openDiffs() } }

    @objc private func showSettings() { package.showSettings() }

    @objc private func checkForUpdates() { package.checkForUpdates() }

    @objc private func openChat(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { await HostMain.openDiffs(at: AlertTarget.task(id: id).url) }
    }

    @objc private func restart() {
        comeForward()
        if HostQuestion.restart(lifecycle.status) { lifecycle.restart() }
    }

    @objc private func stopEverything() {
        comeForward()
        guard HostQuestion.stopEverything(lifecycle.status) else { return }
        // Before the app sees the host go, which has it start another.
        quitApp()
        Task { await lifecycle.stopEverything() }
    }

    /// For a question to show in front, and as Diffs: the host has no icon of its own.
    private func comeForward() {
        HostQuestion.icon = NSWorkspace.shared.icon(forFile: (package.diffsURL ?? Bundle.main.bundleURL).path)
        NSApp.activate()
    }
}
