import Foundation
import Observation

/// A saved command in a project, and its latest run.
///
/// T3 owns the PTY. The host keeps the prompt and finished output across runs.
@MainActor
@Observable
final class Command: Identifiable, Codable {
    let id: UUID
    var title: String
    /// What a run starts; nil until one is saved.
    var script: String?
    /// Read only when importing the old Diffs Run preference into T3.
    let wasDefault: Bool
    /// Only one-off consoles and scripts awaiting import have local content.
    var isProjectScript = false

    private(set) var output = WireCommandOutput()
    private var pid: Int?
    private var runID: UUID?
    var isRunning: Bool { runID != nil }
    /// Where the latest run started: the project folder, or the same folder in
    /// a linked worktree the client that ran it shows.
    private(set) var directory: String?
    private(set) var exitCode: Int32?

    @ObservationIgnored weak var workspace: Workspace?
    @ObservationIgnored private var interrupted = false
    /// Earlier one-off output and this run's prompt, preserved on a T3 history resync.
    @ObservationIgnored private var prefix: [String] = []

    init(id: UUID = UUID(), workspace: Workspace, title: String, script: String?) {
        self.id = id
        wasDefault = false
        self.workspace = workspace
        self.title = title
        self.script = script
    }

    var displayTitle: String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Command" : title
    }

    /// Running companions only need the existing console prefix and the
    /// identity of the PTY to observe. Local windows already have its screen.
    var console: WireCommandOutput {
        var snapshot = output
        if let runID, let pid {
            snapshot.live = TerminalRun(runID: runID, pid: pid, prefix: prefix)
        }
        return snapshot
    }

    // MARK: - Running

    func run(in directory: String, script oneOff: String? = nil) {
        guard let script = (oneOff ?? script)?.trimmingCharacters(in: .whitespacesAndNewlines), !script.isEmpty else { return }
        if oneOff == nil { output.clear() }
        output.appendLine("$ " + script)
        prefix = output.lines
        self.directory = directory
        exitCode = nil
        interrupted = false
        pid = nil
        runID = UUID()
        send(.run, script: script)
    }

    func resume() {
        if isRunning { send(.resume) }
    }

    func stop() {
        if interrupted { terminate() }
        else { send(.input, data: "\u{03}") }
        interrupted = true
    }

    func clearOutput() {
        if isRunning {
            send(.clear)
        } else {
            output.clear()
            terminate()
        }
    }

    func terminate() {
        send(.close)
    }

    private func send(_ action: TerminalAction, script: String? = nil, data: String? = nil) {
        guard let workspace, runID != nil || action == .close else { return }
        let runID = self.runID
        guard let backend = workspace.store?.terminalBackend else {
            output.appendLine("T3 Code is unavailable.")
            finish(-1)
            return
        }
        let request = T3Action.terminal(action: action, workspaceID: workspace.id, commandID: id, runID: runID,
                                      directory: directory, projectRoot: workspace.directory, script: script, data: data)
        Task { [weak self] in
            let response = await backend.send(request)
            guard let self, let runID, self.runID == runID else { return }
            if case .failed(let message) = response {
                output.appendLine(message)
                if action == .run || action == .resume { finish(-1) }
            } else if action == .close {
                finish(-1)
            }
        }
    }

    func receive(_ update: TerminalUpdate) {
        guard update.runID == runID else { return }
        pid = update.pid
        output.receive(update, prefix: &prefix)
        if update.bell == true { ringBell() }
        if let code = update.exitCode { finish(code) }
    }

    private func finish(_ code: Int32) {
        runID = nil
        exitCode = code
        prefix = []
    }

    /// A program rings the bell to ask for attention, as when it's waiting on a reply.
    private func ringBell() {
        NotificationRouting.shared.mac?.alert(commandID: id, commandName: displayTitle, workspaceID: workspace?.id, workspaceName: workspace?.name)
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case id, title, isDefault
        case script = "runScript"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        // Older saves included titleless placeholders for T3 scripts.
        isProjectScript = !container.contains(.title)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        script = try container.decodeIfPresent(String.self, forKey: .script)
        wasDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(script, forKey: .script)
    }
}
