import CryptoKit
import Darwin
import Foundation

/// Only this type knows Claude's undocumented socket location and request shapes.
@MainActor
final class ClaudeDaemonClient {
    private let directory: URL
    private var optionsBeforeRestart: [String: [String]] = [:]

    init(configDirectory: URL) { directory = configDirectory }

    private var socketPath: String {
        let digest = SHA256.hash(data: Data(directory.path.utf8)).hexPrefix(4)
        return "/tmp/cc-daemon-\(getuid())/\(digest)/control.sock"
    }

    nonisolated private func validate(jobID: String) throws {
        guard jobID.count == 8, jobID.allSatisfy(\.isHexDigit) else {
            throw IntegrationError(message: "Invalid Claude background identifier.")
        }
    }

    private func request(_ operation: String, jobID: String, values: [String: Any] = [:]) throws -> Data {
        try validate(jobID: jobID)
        var request = values
        request["proto"] = 1
        request["op"] = operation
        request["short"] = jobID
        if operation != "subscribe" {
            // Never log the daemon key or include it in user-visible errors.
            request["auth"] = try String(contentsOf: directory.appending(path: "daemon/control.key"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try JSONSerialization.data(withJSONObject: request)
    }

    /// The command-line options a job was launched with, which Claude saves to restart it.
    func launchOptions(jobID: String) throws -> [String] {
        if let original = optionsBeforeRestart[jobID] { return original }
        return try jobState(jobID: jobID)["respawnFlags"] as? [String] ?? []
    }

    /// Whether the job is between turns with only shells and watches still running,
    /// not subagents or anything else, as Claude saves it.
    nonisolated func runsOnlyShellsBetweenTurns(jobID: String) -> Bool {
        guard let state = try? jobState(jobID: jobID), state["tempo"] as? String == "idle",
              let kinds = (state["inFlight"] as? [String: Any])?["kinds"] as? [String], !kinds.isEmpty else { return false }
        return kinds.allSatisfy { ["local_bash", "artifact_watch"].contains($0) || $0.hasPrefix("monitor_") }
    }

    /// A permission prompt can coexist with an unrelated blocked state (login or quota).
    /// In that case trust the CLI's explicit dialog but don't present the error as its contents.
    nonisolated func terminalPrompt(jobID: String, waitingFor: String?) -> String? {
        guard let state = try? jobState(jobID: jobID), state["tempo"] as? String == "blocked",
              state["state"] as? String != "blocked",
              let needs = (state["needs"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !needs.isEmpty else { return waitingFor }
        return needs
    }

    /// Claude reads the next worker's flags from the current job file.
    /// Don't report them as active until the new worker has started.
    func withLaunchOptions(_ options: [String], jobID: String, replacing pid: Int32, restart: () async throws -> Void) async throws {
        guard optionsBeforeRestart[jobID] == nil else {
            throw IntegrationError(message: "Claude is already restarting this chat.")
        }
        var state = try jobState(jobID: jobID)
        let original = state["respawnFlags"]
        optionsBeforeRestart[jobID] = original as? [String] ?? []
        defer { optionsBeforeRestart[jobID] = nil }
        state["respawnFlags"] = options
        try JSONSerialization.data(withJSONObject: state).write(to: stateFile(jobID: jobID), options: .atomic)
        do {
            try await restart()
        } catch {
            // Only roll back if the old worker is still running.
            guard kill(pid, 0) == 0 else { throw error }
            var latest = try jobState(jobID: jobID)
            if latest["respawnFlags"] as? [String] == options {
                latest["respawnFlags"] = original
                try JSONSerialization.data(withJSONObject: latest).write(to: stateFile(jobID: jobID), options: .atomic)
            }
            throw error
        }
    }

    /// Claude's saved record of a job.
    nonisolated private func jobState(jobID: String) throws -> [String: Any] {
        guard let state = try JSONSerialization.jsonObject(with: Data(contentsOf: stateFile(jobID: jobID))) as? [String: Any] else {
            throw IntegrationError(message: "Claude's record of this background session could not be read.")
        }
        return state
    }

    nonisolated private func stateFile(jobID: String) throws -> URL {
        try validate(jobID: jobID)
        return directory.appending(path: "jobs/\(jobID)/state.json")
    }

    func reply(_ text: String, jobID: String) async throws {
        let connection = UnixJSONConnection()
        defer { connection.close() }
        let data = try await connection.request(path: socketPath, data: request("reply", jobID: jobID, values: ["text": text]))
        try validate(data)
    }

    func subscribe(jobID: String, onMessage: @escaping (Data) -> Void, onClose: @escaping (Error) -> Void) async throws -> UnixJSONConnection {
        let connection = UnixJSONConnection()
        connection.onMessage = onMessage
        connection.onClose = onClose
        do {
            let first = try await connection.request(path: socketPath, data: request("subscribe", jobID: jobID, values: ["tail": 0]))
            if let value = try JSONSerialization.jsonObject(with: first) as? [String: Any], value["ok"] as? Bool == false {
                try validate(first)
            }
            return connection
        } catch { connection.close(); throw error }
    }

    func interrupt(jobID: String) async throws {
        _ = try await press([0x1b], jobID: jobID) { true }
    }

    /// Shift+Tab has a different meaning while a dialog owns the terminal.
    func canCyclePermissionMode(jobID: String) throws -> Bool {
        let state = try jobState(jobID: jobID)
        return state["tempo"] as? String != "blocked" && state["state"] as? String != "blocked"
    }

    /// Moves the session to its next permission mode, as Shift+Tab does in its terminal.
    func cyclePermissionMode(jobID: String, ifRequested: () -> Bool) async throws -> Bool {
        try await press([0x1b, 0x5b, 0x5a], jobID: jobID) {
            try ifRequested() && canCyclePermissionMode(jobID: jobID)
        }
    }

    private func press(_ keys: [UInt8], jobID: String, when ready: () throws -> Bool) async throws -> Bool {
        let connection = UnixJSONConnection()
        defer { connection.close() }
        let data = try await connection.request(path: socketPath, data: request("attach", jobID: jobID, values: ["cols": 120, "rows": 40]), rawAfterFirstLine: true)
        try validate(data)
        // The attach channel accepts raw terminal input after its JSON handshake.
        // This does not launch a terminal process or render a terminal view.
        // A prompt may have taken focus during the attach handshake.
        guard try ready() else { return false }
        try await connection.sendRaw(Data(keys))
        return true
    }

    private func validate(_ data: Data) throws {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any], response["ok"] as? Bool == true else {
            let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw IntegrationError(message: value?["error"] as? String ?? "Claude rejected the background request.")
        }
    }
}
