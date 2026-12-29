import AppKit
import IOSurface
import WebKit

/// What the host does for this Mac's own app beyond what any client gets:
/// its settings and status, its agents' CLIs, and the browser tabs and
/// simulators its chats show.
@MainActor
final class MacService {
    private let server: HostServer
    private let lifecycle: HostLifecycle
    private let agentFiles = AgentFilesStore()
    /// Tells every app connected.
    var publish: (MacEvent) -> Void = { _ in }
    /// Takes a page's or simulator's picture to the app showing it, in a tab or view of an ID.
    var showFrame: (IOSurface, _ tab: UUID, _ viewer: UUID, _ taken: @escaping @Sendable () -> Void) -> Void = { $3() }
    /// Apps with Diffs in front.
    private var inFront: Set<UUID> = []
    private var watches: [Task<Void, Never>] = []
    /// A menu a page has open, such as its context menu.
    private weak var openMenu: NSMenu?

    init(server: HostServer, lifecycle: HostLifecycle) {
        self.server = server
        self.lifecycle = lifecycle
    }

    func start() {
        let (server, lifecycle) = (server, lifecycle)
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] notification in
            nonisolated(unsafe) let menu = notification.object as? NSMenu
            MainActor.assumeIsolated { self?.openMenu = menu }
        }
        watch { MacEvent.settings(server.integrationSettings.values) }
        watch { MacEvent.browsers(server.browsers.state) }
        watch { MacEvent.simulators(server.simulators.state) }
        // Its parts change with every agent's every step, which isn't worth a message each.
        watch(every: .milliseconds(500)) { MacEvent.status(lifecycle.status) }
    }

    /// Where a new connection starts from.
    var current: [MacEvent] {
        [.settings(server.integrationSettings.values), .status(lifecycle.status),
         .browsers(server.browsers.state), .simulators(server.simulators.state)]
    }

    /// Publishes a state whenever it changes.
    private func watch(every interval: Duration = .zero, _ state: @escaping @MainActor () -> MacEvent) {
        watches.append(Task { [weak self] in
            for await event in Observations({ state() }) {
                guard let self, !Task.isCancelled else { return }
                publish(event)
                if interval > .zero { try? await Task.sleep(for: interval) }
            }
        })
    }

    /// An app disconnected.
    func left(_ client: UUID) {
        setInFront(false, client)
        server.browsers.viewerLeft(client)
        server.simulators.appLeft(client)
    }

    private func setInFront(_ isInFront: Bool, _ client: UUID) {
        let was = NotificationRouting.shared.isMacInFront
        if isInFront { inFront.insert(client) } else { inFront.remove(client) }
        NotificationRouting.shared.isMacInFront = !inFront.isEmpty
        if !was, isInFront { NotificationRouting.shared.onCameToFront(nil) }
    }

    /// Does what only takes a moment, right away and so in the order it was
    /// asked. Nil for what takes longer, which `perform` does.
    func performNow(_ request: MacRequest, for client: UUID) -> MacReply? {
        switch request {
        case .presence(let isInFront): setInFront(isInFront, client)
        case .setSettings(let settings): server.integrationSettings.values = settings
        case .restartHost: Task { lifecycle.restart() }
        case .stopEverything: Task { await lifecycle.stopEverything() }
        case .browser(let request): perform(request, for: client)
        case .simulator(let request): return performNow(request, for: client)
        case .showHostSettings: HostMain.package.showSettings()
        case .unknown: return .failed("This version of the background host doesn’t support that yet. Restart it in Settings → Background.")
        case .approveAgent, .readCLI, .latestCLI, .updateCLI, .agentFiles, .openFile: return nil
        }
        return .done
    }

    func perform(_ request: MacRequest, for client: UUID) async -> MacReply {
        do {
            // The host doesn't move to a new version halfway through an install.
            return try await server.whileAnswering {
                switch request {
                case .approveAgent(let request, let access): return .url(try await AgentGateway.approve(request, access: access, on: server))
                case .readCLI(let provider): return .version(try await AgentCLIInstallation.read(provider).version)
                case .latestCLI(let provider): return .version(try await AgentCLIInstallation.read(provider).latestVersion())
                case .updateCLI(let provider):
                    try await AgentCLIInstallation.read(provider).update()
                    return .version(try await AgentCLIInstallation.read(provider).version)
                case .simulator(.act(let udid, let action)):
                    try await server.simulators.perform(action, on: udid, for: client)
                    return .done
                case .simulator(.chrome(let udid)): return .simulator(await server.simulators.chrome(of: udid))
                case .simulator(.appearance(let udid)):
                    return .simulator(.appearance(await server.simulators.session(udid: udid)?.appearance()))
                case .simulator(.hasApp(let folders)):
                    return .simulator(.hasApp(await Task.detached { SimulatorProjects.runInSimulator(folders: folders) }.value))
                case .agentFiles(let request): return .agentFiles(try await agentFiles.perform(request))
                case .openFile(let path):
                    try await NSWorkspace.shared.open(URL(filePath: path), configuration: NSWorkspace.OpenConfiguration())
                    return .done
                case .presence, .setSettings, .restartHost, .stopEverything, .browser, .simulator, .showHostSettings, .unknown:
                    return .failed("That was to be done right away.")
                }
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func perform(_ request: BrowserRequest, for client: UUID) {
        let browsers = server.browsers
        func tab(_ id: UUID, _ action: (AgentBrowser) -> Void) { if let tab = browsers.tab(id)?.tab { action(tab) } }
        switch request {
        case .newTab(let id, let taskID, let url):
            let tab = browsers.newTab(for: taskID, id: id)
            if let url { Task { try? await tab.open(url) } }
        case .close(let id):
            if let (tab, tabs) = browsers.tab(id) { tabs.close(tab) }
        case .shown(let id):
            if let (tab, tabs) = browsers.tab(id) { tabs.lastShown = tab }
        case .open(let id, let typed): tab(id) { $0.open(typed: typed) }
        case .goBack(let id): tab(id) { tab in Task { try? await tab.goBack() } }
        case .goForward(let id): tab(id) { tab in Task { try? await tab.goForward() } }
        case .reload(let id): tab(id) { tab in Task { try? await tab.reload() } }
        case .stopLoading(let id): tab(id) { $0.webView.stopLoading() }
        case .setViewport(let id, let viewport): tab(id) { tab in Task { await tab.setViewport(viewport) } }
        case .takeControl(let id): tab(id) { $0.takeControl() }
        case .answer(let id, let dialog, let text): tab(id) { $0.answer(text.map(AgentBrowser.Answer.text), to: dialog) }
        case .choose(let id, let dialog, let files): tab(id) { $0.answer(files.map(AgentBrowser.Answer.files), to: dialog) }
        case .view(let id, let frame): tab(id) { show($0, in: frame, for: client) }
        case .input(let id, let input): tab(id) { if $0.viewer == client { take(input, on: $0) } }
        }
    }

    private func show(_ tab: AgentBrowser, in frame: BrowserFrame?, for client: UUID) {
        let id = tab.id
        tab.onFrame = { [weak self] picture, viewer in
            guard let self else { return picture.taken() }
            showFrame(picture.surface, id, viewer, picture.taken)
        }
        tab.onCursor = { [weak self] cursor in self?.publish(.browserCursor(tab: id, cursor)) }
        tab.show(in: frame, for: client)
    }

    private func take(_ input: BrowserInput, on tab: AgentBrowser) {
        // From the run loop rather than the main queue: a menu the page
        // opens runs a loop of its own, and the queue would wait for it to close.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                // As anywhere, a click elsewhere on the page closes the menu.
                if input.isPress, let menu = self?.openMenu {
                    self?.openMenu = nil
                    menu.cancelTracking()
                }
                tab.take(input)
            }
        }
    }

    private func performNow(_ request: SimulatorRequest, for client: UUID) -> MacReply? {
        let simulators = server.simulators
        switch request {
        case .show(let udid, let taskID): simulators.show(udid, in: taskID)
        case .makeCurrent(let udid, let taskID): simulators.makeCurrent(udid, in: taskID)
        case .close(let udid, let taskID): simulators.close(udid, in: taskID)
        case .takeControl(let use): simulators.takeControl(use)
        case .turned(let udid, let quarterTurns): simulators.turned(udid, to: quarterTurns)
        case .stopRecording(let udid): simulators.stopRecording(of: udid)
        case .refresh(let udid):
            Task {
                await simulators.refreshDevices()
                if let udid { _ = await simulators.session(udid: udid) }
            }
        case .watch(let udid, let view):
            simulators.watch(udid, in: view, for: client) { [weak self] picture, taken in
                guard let self else { return taken() }
                showFrame(picture, view, client, taken)
            }
        case .unwatch(let view): simulators.unwatch(view)
        case .input(let use, let event): simulators.take(event, for: use, from: client)
        case .act, .chrome, .appearance, .hasApp: return nil
        }
        return .done
    }
}
