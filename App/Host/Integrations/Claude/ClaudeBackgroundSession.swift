import Foundation

struct ClaudeBackgroundSession: Decodable, Sendable, Equatable {
    let id: String?
    let sessionID: String?
    let cwd: String
    let kind: String
    let startedAt: Double
    let name: String?
    let state: String?
    let status: String?
    let waitingFor: String?
    let pid: Int32?
    /// Set when Claude is busy only with shells that outlived the turn, which the chat shows on their own.
    var isBusyOnlyWithShells = false
    /// Read from the job record when the CLI reports a live dialog.
    var terminalPrompt: String?

    enum CodingKeys: String, CodingKey {
        case id, cwd, kind, startedAt, name, state, status, waitingFor, pid
        case sessionID = "sessionId"
    }

    /// Whether the job's process is still up, rather than a record Claude keeps after it exits.
    nonisolated var isRunning: Bool { pid != nil && state != "stopped" && state != "failed" }

    /// Installing hooks must neither interrupt a turn nor revive a stopped worker.
    nonisolated var canRestartForHooks: Bool { isRunning && !threadStatus.isWorking }

    /// Only a live worker can be waiting for an answer. Its job file can still
    /// contain a dialog or an error from a previous turn.
    nonisolated mutating func readJobState(from daemon: ClaudeDaemonClient) {
        guard kind == "background", isRunning, let id else { return }
        if status == "busy", state != "working" {
            isBusyOnlyWithShells = daemon.runsOnlyShellsBetweenTurns(jobID: id)
        } else if threadStatus == .waiting {
            terminalPrompt = daemon.terminalPrompt(jobID: id, waitingFor: waitingFor)
                ?? "Claude is waiting for input in its terminal."
        }
    }

    /// Busy counts as processing here, shells included, so nothing restarts or stops the job under them.
    nonisolated var threadStatus: AgentThreadStatus {
        status == "busy" ? .processing : shownStatus
    }

    /// What the chat shows, where shells left running after the turn appear on their own.
    nonisolated var shownStatus: AgentThreadStatus {
        if status == "busy", !isBusyOnlyWithShells { return .processing }
        if status == "waiting" { return .waiting }
        switch state {
        case "working": return .idle
        case "done": return .done
        case "failed": return .failed
        case "stopped": return .stopped
        case "blocked": return waitingFor != nil ? .waiting : .idle
        default: return .unknown
        }
    }

    var thread: AgentThread? {
        guard kind == "background", let sessionID, UUID(uuidString: sessionID) != nil else { return nil }
        let title = name.flatMap { $0.isEmpty || $0 == id ? nil : $0 } ?? "New Claude thread"
        return AgentThread(sessionID: sessionID, provider: .claude, title: title,
                           directory: cwd, updatedAt: Date(timeIntervalSince1970: startedAt / 1000), status: shownStatus, isMainTask: true)
    }
}
