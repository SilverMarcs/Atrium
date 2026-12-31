import Foundation

enum HostStorage {
    static let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
}

@main
@MainActor
struct ClaudeDecisionTests {
    static func main() async throws {
        let bridge = AgentBridgeServer()
        let commandFile = HostStorage.directory.appending(path: "command")
        if CommandLine.arguments.last == "first" {
            // Terminate the first host with all three decisions still pending.
            let endpoint = try await bridge.start()
            var requests = Set<Data>()
            bridge.onClaudeHook = { body in
                precondition(requests.insert(body).inserted)
                if requests.count == 3 { exit(0) }
                try await Task.sleep(for: .seconds(20))
                fatalError("Missing requests")
            }
            let settings = try ClaudeDecisionHook.settings(bridge: bridge, endpoint: endpoint)
            let command = settings["command"] as! String
            precondition(!command.contains(endpoint.token))
            try command.write(to: commandFile, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .seconds(25))
            fatalError("First bridge did not receive the decisions")
        }

        let host = Process()
        host.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        host.arguments = [HostStorage.directory.path, "first"]
        try host.run()
        var clients: [(Process, Pipe, Data)] = []
        defer {
            if host.isRunning { host.terminate() }
            for (client, _, _) in clients where client.isRunning { client.terminate() }
        }
        try await waitUntil { FileManager.default.fileExists(atPath: commandFile.path) }
        let command = try String(contentsOf: commandFile, encoding: .utf8)
        for index in 1...3 {
            let input = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": index == 3 ? "PreToolUse" : "PermissionRequest",
                "agent_id": "agent-\(index)", "tool_input": ["command": "echo '$HOME' \n🐛"]
            ])
            let process = Process(), stdin = Pipe(), stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", command]
            process.standardInput = stdin
            process.standardOutput = stdout
            try process.run()
            clients.append((process, stdout, input))
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
        }
        try await waitUntil { !host.isRunning }
        precondition(host.terminationStatus == 0)
        // Also miss one retry while the listener is down.
        try await Task.sleep(for: .milliseconds(1400))
        precondition(clients.allSatisfy { $0.0.isRunning })
        var received = Set<Data>()
        bridge.onClaudeHook = { body in
            precondition(received.insert(body).inserted)
            return body
        }
        let endpoint = try await bridge.start()
        try await waitUntil { clients.allSatisfy { !$0.0.isRunning } }
        for (process, output, input) in clients {
            precondition(process.terminationStatus == 0)
            precondition(output.fileHandleForReading.readDataToEndOfFile() == input)
        }
        precondition(received.count == 3)
        // A rejected hook is terminal. Do not retry it or manufacture an answer.
        let invalid = AgentBridgeServer.Endpoint(port: endpoint.port, token: "invalid")
        let rejected = try ClaudeDecisionHook.settings(bridge: bridge, endpoint: invalid)
        let client = Process(), output = Pipe()
        client.executableURL = URL(fileURLWithPath: "/bin/bash")
        client.arguments = ["-c", rejected["command"] as! String]
        client.standardInput = FileHandle.nullDevice
        client.standardOutput = output
        try client.run()
        defer { if client.isRunning { client.terminate() } }
        try await waitUntil { !client.isRunning }
        precondition(client.terminationStatus != 0 && output.fileHandleForReading.readDataToEndOfFile().isEmpty)
        precondition(received.count == 3)
        try await checkSavedPrompt()
        print("Claude decision reconnect and saved dialog checks passed")
    }

    static func checkSavedPrompt() async throws {
        let directory = HostStorage.directory.appending(path: "jobs/1234abcd")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let daemon = ClaudeDaemonClient(configDirectory: HostStorage.directory)
        let file = directory.appending(path: "state.json")
        func listing(_ state: String, status: String? = nil, waitingFor: String? = nil) throws -> ClaudeBackgroundSession {
            var row: [String: Any] = ["id": "1234abcd", "kind": "background", "cwd": "/", "startedAt": 0, "state": state]
            if state != "stopped" { row["pid"] = 42 }
            row["status"] = status
            row["waitingFor"] = waitingFor
            let data = try JSONSerialization.data(withJSONObject: row)
            var session = try JSONDecoder().decode(ClaudeBackgroundSession.self, from: data)
            session.readJobState(from: daemon)
            return session
        }
        // A relaunch has no turn-start event and the dialog may be the worker's only activity.
        try Data(#"{"state":"working","tempo":"blocked","needs":"approve Bash","inFlight":{"tasks":0}}"#.utf8).write(to: file)
        let canCycleWithPrompt = try daemon.canCyclePermissionMode(jobID: "1234abcd")
        precondition(!canCycleWithPrompt)
        let waiting = try listing("blocked", status: "waiting", waitingFor: "permission prompt")
        precondition(waiting.terminalPrompt == "approve Bash" && !waiting.canRestart)
        let stopped = try listing("stopped")
        precondition(stopped.terminalPrompt == nil && !stopped.canRestart)
        let idle = try listing("working", status: "idle")
        precondition(idle.terminalPrompt == nil && idle.canRestart)
        try Data(#"{"state":"working","tempo":"active"}"#.utf8).write(to: file)
        let canCycleWhileWorking = try daemon.canCyclePermissionMode(jobID: "1234abcd")
        precondition(canCycleWhileWorking)
        let busy = try listing("working", status: "busy")
        precondition(!busy.canRestart)
        try Data(#"{"state":"blocked","tempo":"blocked","needs":"login required"}"#.utf8).write(to: file)
        let login = try listing("blocked")
        precondition(login.terminalPrompt == nil)
        let both = try listing("blocked", status: "waiting", waitingFor: "permission prompt")
        precondition(both.terminalPrompt == "permission prompt")

        // The chat looks done but a surviving shell still belongs to the worker.
        try Data(#"{"state":"done","tempo":"idle","inFlight":{"kinds":["local_bash"]}}"#.utf8).write(to: file)
        let shells = try listing("done", status: "busy")
        precondition(shells.shownStatus == .done && !shells.canRestart)

        // Staged respawn flags must never claim a failed switch succeeded.
        let original = ["--permission-mode", "default"]
        let updated = ["--permission-mode", "bypassPermissions"]
        try JSONSerialization.data(withJSONObject: ["respawnFlags": original]).write(to: file)
        do {
            try await daemon.withLaunchOptions(updated, jobID: "1234abcd", replacing: getpid()) {
                let reported = try daemon.launchOptions(jobID: "1234abcd")
                precondition(reported == original)
                throw CancellationError()
            }
            preconditionFailure("Expected failed restart")
        } catch is CancellationError {}
        let restored = try daemon.launchOptions(jobID: "1234abcd")
        precondition(restored == original)
        try await daemon.withLaunchOptions(updated, jobID: "1234abcd", replacing: getpid()) {}
        let confirmed = try daemon.launchOptions(jobID: "1234abcd")
        precondition(confirmed == updated)
    }

    static func waitUntil(_ ready: () -> Bool) async throws {
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw IntegrationError(message: "Timed out waiting for the decision hook")
    }
}
