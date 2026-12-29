import AppKit
import IOSurface

// Stand-ins for the unrelated host services that the registry observes.
struct ClientDevice {}
enum AgentAccess { case readOnly }
enum HostStorage { static let media = URL.temporaryDirectory.appending(path: "Media") }
struct IntegrationSettings {}
struct AgentThread {
    struct Status { let isWorking: Bool }
    let id: String
    let status: Status
}
enum AgentBrowsers { static let turnEndGrace = Duration.seconds(4) }
enum BrowserTools { static let longestWait = 50 }

@main
struct SimulatorChecks {
    static func main() async throws {
        let root = URL(filePath: CommandLine.arguments[1])
        try "".write(to: root.appending(path: "build.gradle.kts"), atomically: true, encoding: .utf8)
        precondition(!SimulatorProjects.runInSimulator(folders: [root.path]))
        let module = root.appending(path: "app/src/main")
        try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
        try "<manifest/>".write(to: module.appending(path: "AndroidManifest.xml"), atomically: true, encoding: .utf8)
        precondition(SimulatorProjects.runInSimulator(folders: [root.path]))

        let xml = """
            <hierarchy rotation="1">
              <node package="com.example" bounds="[0,0][2400,1080]" class="android.widget.FrameLayout">
                <node resource-id="login" class="android.widget.Button" text="Sign in" bounds="[30,60][330,210]" enabled="true"/>
                <node class="android.widget.EditText" text="private" password="true" bounds="[60,210][300,360]"/>
                <node text="covered" bounds="[315,284][751,181]"/>
                <node text="hidden" bounds="[2401,0][2500,30]"/>
                <node clickable="true" bounds="[0,360][300,450]">
                  <node text="Network" bounds="[0,360][240,450]"/>
                </node>
              </node>
            </hierarchy>
            """
        func parse(_ xml: String) throws -> SimulatorAccessibility.Snapshot {
            try AndroidEmulator.parse(xml, size: CGSize(width: 800, height: 360), display: CGSize(width: 1080, height: 2400))
        }
        let snapshot = try parse(xml)
        precondition(snapshot.app == "com.example" && snapshot.elements.count == 4)
        let button = snapshot.elements[0]
        precondition(button.frame == CGRect(x: 10, y: 20, width: 100, height: 50))
        precondition(button.role == "Button" && button.identifier == "login" && button.label == "Sign in")
        precondition(snapshot.elements[1].label == nil && snapshot.elements[1].value == nil)
        let row = snapshot.elements[2]
        precondition(row.role == "Button" && row.label == "Network")
        try snapshot.validateAndroidTarget(row, ref: "e3", app: snapshot.app)
        for changed in [xml.replacingOccurrences(of: "Network", with: "Storage"),
                        xml.replacingOccurrences(of: "com.example", with: "another.app")] {
            let replacement = try parse(changed)
            do {
                try replacement.validateAndroidTarget(row, ref: "e3", app: snapshot.app)
                fatalError("A stale ref passed validation")
            } catch is SimulatorError {}
        }
        print("Android project and accessibility checks passed")

        try checkLink()
        print("Held input and older host checks passed")

        // Optional smoke test on a caller-supplied test simulator, leaving it running.
        for id in CommandLine.arguments.dropFirst(2) { try await exercise(id) }
    }

    static func checkLink() throws {
        // What an app holds down is let go in full, and only what it holds.
        let point = CGPoint(x: 0.5, y: 0.5), command: UInt16 = 0x37
        var held = HeldInput()
        for event in [SimulatorInputEvent.key(command, down: true), .key(0x09, down: true), .key(0x09, down: false),
                      .touch(.began, at: .zero, second: nil), .touch(.moved, at: point, second: nil), .button(.lock, down: true), .press(.home)] {
            held = held.after(event)
        }
        precondition(held.holdsCommand && held.releases.count == 3)
        for event in [SimulatorInputEvent.touch(.ended, at: point, second: nil), .key(command, down: false), .button(.lock, down: false)] {
            precondition(held.releases.contains(event) && held.isReleased(by: event))
        }
        precondition(!held.isReleased(by: .key(0x09, down: false)) && !held.isReleased(by: .key(command, down: true)))
        for event in held.releases { held = held.after(event) }
        precondition(held.releases.isEmpty && !held.holdsCommand)

        // A host up to 1.4.3 says nothing of the simulators there are.
        let older = #"{"shown":{"task":["A"]},"agentUsing":[],"asksBeforeUserInput":[],"quarterTurns":{},"recording":[]}"#
        let state = try JSONDecoder().decode(SimulatorsState.self, from: Data(older.utf8))
        precondition(state.library == nil && state.shown == ["task": ["A"]])
    }

    /// What the app does with a simulator: its pictures, input and actions.
    static func use(_ host: AgentSimulators, _ session: SimulatorSession) async throws {
        let (id, view, client) = (session.udid, UUID(), UUID())
        let use = SimulatorsState.Use(taskID: "test", udid: id)
        var pictures = 0, waiting: [@Sendable () -> Void] = [], takes = false
        host.watch(id, in: view, for: client) { _, taken in
            pictures += 1
            if takes { taken() } else { waiting.append(taken) }
        }
        func swipe() async throws {
            for step in 0...20 {
                let point = CGPoint(x: 0.8 - Double(step) * 0.03, y: 0.5)
                host.take(.touch(step == 0 ? .began : .moved, at: point, second: nil), for: use, from: client)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await swipe()
        precondition((1...3).contains(pictures), "\(pictures) pictures went to an app that took none")
        takes = true
        for taken in waiting { taken() }
        try await swipe()
        precondition(pictures > 6, "Only \(pictures) pictures came of a swipe")
        precondition(host.held[client]?[id]?.releases.count == 1)

        guard case .chrome(let chrome, _) = try await host.chrome(of: id) else { fatalError() }
        if let chrome {
            precondition(NSImage(data: chrome.bodyImage)?.size == chrome.body.size && chrome.screen.size == session.screen.mainPointSize)
        }
        let size = session.state.pointSize
        try await host.perform(.rotate(clockwise: true), on: id, for: client)
        if !session.device.isAndroid {
            precondition(host.state.library?.open[id]?.screenTurns == 1 && size == session.state.pointSize)
            // The next host takes the turn on, before and after it opens the simulator.
            let defaults = UserDefaults(suiteName: "diffs-simulators-check")!
            defer { defaults.removePersistentDomain(forName: "diffs-simulators-check") }
            host.keep(forNextHost: true, in: defaults)
            let next = AgentSimulators(defaults: defaults)
            precondition(host.state.quarterTurns == [id: 1] && next.state.quarterTurns == [id: 1])
            let reopened = await next.session(udid: id)
            precondition(reopened?.quarterTurns == 1 && next.state.quarterTurns == [id: 1])
        }
        try await host.perform(.rotate(clockwise: false), on: id, for: client)
        try await host.perform(.setClipboard("Diffs check"), on: id, for: client)

        host.appLeft(client)
        precondition(host.watches.isEmpty && host.held[client] == nil)
        let last = pictures
        host.take(.press(.home), for: use, from: client)
        try await Task.sleep(for: .seconds(1))
        precondition(pictures == last, "Pictures went on to an app that left")
        host.appLeft(client)
    }

    static func exercise(_ id: String) async throws {
        _ = NSApplication.shared
        let host = AgentSimulators()
        let tools = SimulatorTools(simulators: host).tools
        @discardableResult
        func call(_ name: String, _ args: [String: Any] = [:]) async throws -> ToolServer.Reply {
            let tool = tools.first { $0.name == "simulator_" + name }!
            return try await tool.reply(.init(arguments: args, credential: .localAgent, caller: "test"))
        }
        // A tool can open by UDID before any listing, racing the tab's first lookup.
        if UUID(uuidString: id) != nil {
            async let first = host.session(udid: id)
            async let second = host.session(udid: id)
            let (a, b) = await (first, second)
            precondition(a != nil && a === b && host.sessions[id] === a)
        }
        let list = try await call("list")
        precondition(list.text.contains(id))
        try await call("open", ["udid": id])
        let session = await host.session(for: "test")!
        let app = session.device.isAndroid ? "com.android.settings" : "com.apple.Preferences"
        try await call("act", ["action": "launch", "bundle_id": app, "snapshot": false])
        let result = try await call("snapshot")
        precondition(result.text.contains("[ref=e"))
        let png = try await session.screenshot(points: true)
        precondition(NSImage(data: png) != nil)
        try await call("act", ["action": "button", "button": "home", "snapshot": false])
        // The agent's turn is under way, so the user's input waits until they take control.
        host.take(.key(0, down: true), for: .init(taskID: "test", udid: id), from: UUID())
        precondition(host.held.isEmpty)
        host.takeControl(.init(taskID: "test", udid: id))
        try await use(host, session)
        do {
            try await call("act", ["action": "button", "button": "home"])
            fatalError("An agent acted after user takeover")
        } catch let error as ToolServer.Failure {
            precondition(error.message == AgentSimulators.userTookControlReply)
        }
        try await call("close")
        precondition(host.shown["test"] == nil && session.isBooted)
        print("Simulator tool checks passed for \(id)")
    }
}
