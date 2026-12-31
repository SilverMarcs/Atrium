import AppKit
import SwiftUI

/// The window of a host on its own: what a Mac needs before another device
/// can use it. It asks the host for changes as an app on this Mac would.
@MainActor
final class HostWindow: NSObject, NSWindowDelegate {
    private let server: HostServer
    private var window: NSWindow?
    private var connection: ServerConnection?

    init(server: HostServer) {
        self.server = server
    }

    func show() {
        if window == nil { open() }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        // Also when macOS doesn't let the host come to the front.
        window?.orderFrontRegardless()
    }

    private func open() {
        let connection = server.connectLocally { _ in }
        self.connection = connection
        let content = HostSettingsView(server: server, connection: connection) { [weak self] in self?.send($0) }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content))
        window.title = StandaloneHost.name
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(CGSize(width: 480, height: 640))
        window.center()
        self.window = window
        NSApp.mainMenu = Self.menu
    }

    private func send(_ request: HostRequest) {
        guard let connection else { return }
        Task { _ = await server.handle(request, from: connection) }
    }

    /// Back from Terminal, a missing agent may be installed.
    func windowDidBecomeKey(_ notification: Notification) {
        if server.agents.contains(where: { !$0.isInstalled }) { send(.refreshTasks) }
    }

    func windowWillClose(_ notification: Notification) {
        if let connection { server.disconnect(connection) }
        (window, connection) = (nil, nil)
    }

    /// Never shown, as the host has no menu bar, but it's what gives the window its shortcuts.
    private static let menu: NSMenu = {
        let shortcuts = NSMenu()
        for (title, action, key) in [
            ("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a"),
            ("Close", #selector(NSWindow.performClose(_:)), "w"),
        ] {
            shortcuts.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = shortcuts
        return main
    }()
}

private struct HostSettingsView: View {
    let server: HostServer
    let connection: ServerConnection
    let send: (HostRequest) -> Void

    var body: some View {
        Form {
            Section {
                ForEach(server.agents, id: \.provider) { agent in
                    LabeledContent(agent.provider.name) {
                        Label(agent.isInstalled ? "Installed" : "Not installed", systemImage: "circle.fill")
                            .labelStyle(StatusLabelStyle(color: agent.isInstalled ? .green : .secondary))
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Agents")
            } footer: {
                if !server.agents.contains(where: \.isInstalled) {
                    Text("Install one and sign in to it in Terminal.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            DictationSettingsSection(state: server.dictation, connected: true) { request in
                await server.handle(request, from: connection)
            }
            RemoteAccessSections(access: server.remoteAccess, icon: server.hostIcon, send: send)
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, minHeight: 360)
    }
}
