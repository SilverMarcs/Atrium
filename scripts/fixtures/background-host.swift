import AppKit

/// Drives a running background host as Diffs does, over the same XPC link:
/// one command a run, printing what came of it. The lifecycle test uses some;
/// the rest are for trying things by hand.
@main
@MainActor
enum BackgroundHostClient {
    static func main() async {
        let arguments = CommandLine.arguments.dropFirst()
        let command = arguments.first ?? "status"
        let rest = Array(arguments.dropFirst())
        if command == "remote", let address = rest.first { return await remote(address) }
        let link = Link()
        guard await link.connect() else { fail("No hello from the host") }
        do {
            switch command {
            case "hello": print(link.hello?.hostID ?? "")
            case "status":
                try await wait("status") { link.status != nil }
                print(String(decoding: try JSONEncoder().encode(link.status), as: UTF8.self))
            case "settings": print(String(decoding: try JSONEncoder().encode(link.settings), as: UTF8.self))
            case "restart": _ = try await link.perform(.restartHost)
            case "stop": _ = try await link.perform(.stopEverything)
            case "request": try await request(rest, on: link)
            case "hold":
                // Stays connected and says when the host goes.
                print("connected"); fflush(stdout)
                while !link.isClosed { try await Task.sleep(for: .milliseconds(50)) }
                print("closed")
            case "tabs":
                // The browser tabs and simulators each chat has.
                for (task, tabs) in link.browsers { for tab in tabs.tabs { print("page", task, tab.url?.absoluteString ?? "blank") } }
                for (task, udids) in link.simulators.shown { print("simulators", task, udids) }
            case "page": try await page(rest, on: link)
            case "agents":
                // `~/.agents` as Settings shows it.
                guard case .agentFiles(let files) = try await link.perform(.agentFiles(.read)) else { fail("No agent files") }
                print(files.folderURL.path, files.instructions?.text ?? "no instructions", files.skills.map(\.folderName))
                for link in files.links { print(link.displayProviderPath, link.status) }
            case "open": print(try await link.perform(.openFile(path: rest[0])))
            case "simulator":
                // Gives a task a simulator, as the user picking one does, or takes it out.
                guard rest.count >= 2 else { fail("simulator <udid> <task> [close]") }
                let isClosing = rest.last == "close"
                print(try await link.perform(.simulator(isClosing ? .close(udid: rest[0], taskID: rest[1]) : .show(udid: rest[0], taskID: rest[1]))))
            default: fail("Unknown command \(command)")
            }
        } catch { fail(error.localizedDescription) }
        exit(0)
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }

    static func wait(_ what: String, seconds: Double = 10, until condition: () -> Bool) async throws {
        let end = Date.now.addingTimeInterval(seconds)
        while !condition() {
            if Date.now > end { fail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// `request <name> [arguments]`: what any client can ask.
    static func request(_ arguments: [String], on link: Link) async throws {
        switch arguments.first {
        case "tasks":
            link.onEvent = { event in
                if case .tasks(let snapshot) = event {
                    print("\(snapshot.tasks.count) tasks, \(snapshot.workspaces.count) projects, \(snapshot.providers.filter(\.isAvailable).count) providers")
                    exit(0)
                }
            }
            _ = try await link.request(.subscribe(.tasks))
            // The host itself waits up to 10 seconds for every agent's chats.
            try await Task.sleep(for: .seconds(20))
            fail("No tasks")
        case "remote":
            _ = try await link.request(.setRemoteAccess(arguments.last == "on"))
            print("remote access \(arguments.last ?? "")")
        case "link":
            link.onEvent = { event in
                if case .remoteAccess(let access) = event, let url = access.pairingLink {
                    print(url.absoluteString)
                    exit(0)
                }
            }
            _ = try await link.request(.subscribe(.remoteAccess))
            try await Task.sleep(for: .seconds(10))
            fail("No pairing link")
        case "project":
            guard case .workspace(let id) = try await link.request(.addWorkspace(paths: [arguments[1]])) else { fail("Not added") }
            print(id)
        case "run":
            // `run <project> <folder> <script>` runs a command in a project.
            guard let project = UUID(uuidString: arguments[1]),
                  case .command(let id) = try await link.request(.workspace(id: project, action: .idleTerminal)) else { fail("No terminal") }
            print(try await link.request(.command(workspaceID: project, commandID: id, action: .run(directory: arguments[2], script: arguments[3]))))
        case "chat":
            // `chat <provider> <project> <prompt>` starts one.
            guard let provider = AgentProvider(rawValue: arguments[1]), let project = UUID(uuidString: arguments[2]) else { fail("chat <provider> <project> <prompt>") }
            let composed = try await link.request(.compose(provider: provider, workspaceID: project))
            guard case .task(let id) = composed else { fail("\(composed)") }
            print(id, try await link.request(.prompt(taskID: id, text: arguments[3], images: [])))
        default: fail("Unknown request")
        }
    }

    /// Pairs as a phone does, through the relay, then stays connected,
    /// reconnecting as one does, and says when it gets in and is dropped.
    static func remote(_ address: String) async {
        guard let url = URL(string: address), let pairing = PairingLink(url: url) else { fail("Not a pairing link") }
        let host = PairedHost(link: pairing)
        let device = ClientDevice(id: UUID(), name: "Test phone")
        var token: String?
        setbuf(stdout, nil)
        while true {
            let connection = RemoteHostConnection(host: host, over: RelayClientChannel(hostID: host.id, waitsForHost: true))
            var isClosed = false
            connection.onReady = {
                Task {
                    do {
                        let request: HostRequest = token.map { .authenticate(token: $0, deviceID: device.id) } ?? .pair(secret: pairing.secret, device: device)
                        let reply = try await connection.request(request, key: nil)
                        if case .paired(let new) = reply { token = new }
                        print(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)), token == nil ? "refused \(reply)" : "in")
                        _ = try await connection.request(.subscribe(.tasks), key: nil)
                    } catch { print("  lost before it was in: \(error.localizedDescription)") }
                }
            }
            connection.onEvent = { event in
                if case .tasks(let snapshot) = event { print("  \(snapshot.tasks.count) tasks, \(snapshot.workspaces.count) projects") }
            }
            connection.onClose = { reason in
                print(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true)), "dropped:", reason ?? "closed")
                isClosed = true
            }
            connection.start()
            while !isClosed { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// `page <folder>`: what else a user does to a page, on one made here
    /// that says what reached it in its title.
    static func page(_ arguments: [String], on link: Link) async throws {
        guard let folder = arguments.first.map({ URL(filePath: $0, directoryHint: .isDirectory) }) else { fail("page <folder>") }
        let html = """
            <!doctype html><title>ready</title><style>body { margin: 0 } input, div { position: absolute; left: 0; width: 300px; height: 50px }
            #wide { overflow-x: scroll } #wide p { width: 2000px; height: 10px }</style>
            <input id=text oninput="document.title = 'text ' + value">
            <div style="top: 100px" onmouseenter="document.title = 'over'" onmouseleave="document.title = 'left'"></div>
            <div style="top: 200px" ondragover="event.preventDefault()" ondrop="event.preventDefault(); document.title = 'dropped ' + event.dataTransfer.files[0].name"></div>
            <div id=wide style="top: 300px"><p></p></div>
            <script>if (location.hash) document.title = 'second'</script>
            """
        let file = folder.appending(path: "page.html")
        try Data(html.utf8).write(to: file)
        let (tab, task) = (UUID(), "test:page")
        func state() -> BrowserTabState? { link.browsers[task]?.tabs.first { $0.id == tab } }
        func send(_ request: BrowserRequest) async throws { _ = try await link.perform(.browser(request)) }
        func title(_ title: String) async throws { try await wait("“\(title)”, not “\(state()?.title ?? "")”") { state()?.title == title } }
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) async throws {
            try await send(.input(tab: tab, .mouse(.init(
                type: type.rawValue, location: CGPoint(x: x, y: y), modifiers: 0, clicks: type == .mouseMoved ? 0 : 1, button: 0, pressure: 0))))
        }
        func swipe(_ distance: Int, at y: Double) async throws {
            // Began, changed and ended, as a trackpad's scroll goes.
            for (phase, step) in [(1, 0), (2, distance / 2), (2, distance / 2), (4, 0)] {
                let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(step), wheel3: 0)!
                event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase))
                event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                try await send(.input(tab: tab, .gesture(event.data! as Data, location: CGPoint(x: 100, y: y))))
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        // All at once, as when a tab opens on screen.
        let frame = BrowserFrame(rect: CGRect(x: 200, y: 200, width: 600, height: 400), scale: 2, isVisible: true)
        link.post(.browser(.newTab(id: tab, taskID: task, url: file)))
        link.post(.browser(.view(tab: tab, frame)))
        try await title("ready")
        try await wait("a picture") { link.pictures > 0 }

        try await mouse(.leftMouseDown, 50, 25)
        try await mouse(.leftMouseUp, 50, 25)
        try await send(.input(tab: tab, .insertText("e", replacing: 0)))
        try await send(.input(tab: tab, .insertText("é", replacing: 1)))
        try await title("text é")
        try await mouse(.mouseMoved, 100, 125)
        try await title("over")
        try await mouse(.mouseExited, 700, 125)
        try await title("left")

        let pasteboard = NSPasteboard(name: .drag)
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL])
        for phase in [BrowserInput.Drag.Phase.entered, .moved, .dropped] {
            try await send(.input(tab: tab, .drag(.init(phase: phase, location: CGPoint(x: 100, y: 225), operations: NSDragOperation.copy.rawValue))))
            try await Task.sleep(for: .milliseconds(200))
        }
        try await title("dropped page.html")

        try await send(.open(tab: tab, typed: file.absoluteString + "?2#second"))
        try await title("second")
        try await swipe(400, at: 50)
        // As it was left.
        try await title("dropped page.html")
        try await swipe(-400, at: 325)
        try await Task.sleep(for: .seconds(1))
        guard state()?.title == "dropped page.html" else { fail("A swipe over something that scrolls sideways left the page") }
        try await swipe(-400, at: 50)
        try await title("second")

        var hidden = frame
        hidden.isVisible = false
        try await send(.view(tab: tab, hidden))
        try await Task.sleep(for: .milliseconds(500))
        let pictures = link.pictures
        try await mouse(.leftMouseDown, 50, 25)
        try await send(.input(tab: tab, .insertText("x", replacing: 0)))
        try await title("text x")
        guard link.pictures == pictures else { fail("Pictures of a page nobody can see") }
        try await send(.view(tab: tab, frame))
        try await wait("a picture again") { link.pictures > pictures }

        // A click that opens a popup, whose own click hands its result back and closes it.
        let popup = folder.appending(path: "popup.html"), shop = folder.appending(path: "shop.html")
        try Data("<style>body { margin: 0 } button { width: 600px; height: 400px }</style><button onclick=\"opener.postMessage('signed in', '*'); window.close()\">OK</button>".utf8).write(to: popup)
        try Data("<title>shop</title><button style='position: fixed; inset: 0' onclick=\"open('popup.html', 'signin', 'width=500,height=600')\">Sign in</button><script>onmessage = event => document.title = event.data</script>".utf8).write(to: shop)
        try await send(.open(tab: tab, typed: shop.absoluteString))
        try await title("shop")
        func click(_ tab: UUID) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                try await send(.input(tab: tab, .mouse(.init(type: type.rawValue, location: CGPoint(x: 100, y: 100), modifiers: 0, clicks: 1, button: 0, pressure: 0))))
            }
        }
        try await click(tab)
        func opened() -> BrowserTabState? { link.browsers[task]?.tabs.first { $0.opener == tab } }
        try await wait("the popup's tab") { opened()?.url?.lastPathComponent == "popup.html" && opened()?.isLoading == false }
        try await send(.view(tab: tab, nil))
        try await send(.view(tab: opened()!.id, frame))
        try await Task.sleep(for: .milliseconds(500))
        try await click(opened()!.id)
        try await wait("the popup to close") { opened() == nil }
        try await title("signed in")

        try await send(.close(tab: tab))
        try await wait("the tab to close") { state() == nil }
        print("ok")
    }
}

/// The least of an app's end of the link.
@MainActor
final class Link {
    let channel = LinkChannel()
    private(set) var hello: HostHello?
    private(set) var status: HostStatus?
    private(set) var settings: HostSettings?
    private(set) var browsers: [String: BrowserTabsState] = [:]
    private(set) var simulators = SimulatorsState()
    private(set) var pictures = 0
    private(set) var isClosed = false
    var onEvent: (HostEvent) -> Void = { _ in }
    private var nextID: UInt32 = 0
    private var replies: [UInt32: CheckedContinuation<HostReply, any Error>] = [:]
    private var macReplies: [UInt32: CheckedContinuation<MacReply, any Error>] = [:]

    func connect() async -> Bool {
        channel.onData = { [weak self] data, taken in
            let frame = try? HostCodec.decode(ServerLinkFrame.self, from: data, binary: true)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if let frame { self?.receive(frame) } }
                taken()
            }
        }
        channel.onSurface = { [weak self] _, _, taken in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pictures += 1 }
                taken()
            }
        }
        channel.onClose = { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.closed() } } }
        channel.start()
        send(.mac(id: 0, request: .presence(isInFront: false)))
        let end = Date.now.addingTimeInterval(15)
        while hello == nil, !isClosed, Date.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        return hello != nil
    }

    private func closed() {
        isClosed = true
        for reply in replies.values { reply.resume(throwing: CocoaError(.xpcConnectionInterrupted)) }
        for reply in macReplies.values { reply.resume(throwing: CocoaError(.xpcConnectionInterrupted)) }
        (replies, macReplies) = ([:], [:])
    }

    private func send(_ frame: ClientLinkFrame) {
        guard let data = try? HostCodec.encode(frame, binary: true) else { return }
        channel.queue.async { [channel] in channel.send(data) }
    }

    func request(_ request: HostRequest) async throws -> HostReply {
        nextID += 1
        let id = nextID
        return try await withCheckedThrowingContinuation {
            replies[id] = $0
            send(.host(ClientFrame(id: id, request: request, key: nil)))
        }
    }

    func post(_ request: MacRequest) { send(.mac(id: 0, request: request)) }

    func perform(_ request: MacRequest) async throws -> MacReply {
        nextID += 1
        let id = nextID
        let reply = try await withCheckedThrowingContinuation {
            macReplies[id] = $0
            send(.mac(id: id, request: request))
        }
        if case .failed(let message) = reply { BackgroundHostClient.fail(message) }
        return reply
    }

    private func receive(_ frame: ServerLinkFrame) {
        switch frame {
        case .host(.event(.hello(let hello))): self.hello = hello
        case .host(.event(let event)): onEvent(event)
        case .host(.reply(let id, let reply)): replies.removeValue(forKey: id)?.resume(returning: reply)
        case .reply(let id, let reply): macReplies.removeValue(forKey: id)?.resume(returning: reply)
        case .event(.status(let status)): self.status = status
        case .event(.settings(let settings)): self.settings = settings
        case .event(.browsers(let browsers)): self.browsers = browsers
        case .event(.simulators(let simulators)): self.simulators = simulators
        case .event: break
        }
    }
}
