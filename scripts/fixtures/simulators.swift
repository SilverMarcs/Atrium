import AppKit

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

        // Optional smoke test on a caller-supplied test simulator, leaving it running.
        for id in CommandLine.arguments.dropFirst(2) { try await exercise(id) }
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
        host.takeControl(.init(taskID: "test", udid: id))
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
