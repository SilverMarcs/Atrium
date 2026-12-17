import Foundation
import Observation

/// Typing into one of a project's saved commands, on whichever host it's on:
/// a reply while it runs, or a one-off script in the checkout the project shows
/// while it doesn't. One-off scripts can be recalled; replies aren't kept, as
/// they may be passwords. Each command has one, kept while other pages show.
@MainActor
@Observable
final class CommandConsole {
    let host: HostClient
    let workspaceID: UUID
    let commandID: UUID
    var draft = ""
    private var history: [String] = []
    /// The history entry shown in place of the draft, while recalling.
    private var recalled: Int?
    private var draftBeforeRecall = ""
    // Inherited T3 project scripts can have the same ID in multiple projects.
    private struct Key: Hashable {
        let hostID: String
        let workspaceID: UUID
        let commandID: UUID
    }
    private static var consoles: [Key: CommandConsole] = [:]

    private init(host: HostClient, workspaceID: UUID, commandID: UUID) {
        self.host = host
        self.workspaceID = workspaceID
        self.commandID = commandID
    }

    /// The console of a command, with what was typed and run in it so far.
    static func of(_ commandID: UUID, in workspaceID: UUID, on host: HostClient) -> CommandConsole {
        let key = Key(hostID: host.id, workspaceID: workspaceID, commandID: commandID)
        if let console = consoles[key], console.host === host { return console }
        let console = CommandConsole(host: host, workspaceID: workspaceID, commandID: commandID)
        consoles[key] = console
        return console
    }

    var command: WireCommand? { host.commands[workspaceID]?.first { $0.id == commandID } }
    var output: WireCommandOutput? { host.commandOutputs[topic] }
    var topic: HostTopic { .commandOutput(workspaceID: workspaceID, commandID: commandID) }
    /// Where a run starts: the project folder in the checkout the project shows.
    var directory: String { host.scope(for: workspaceID).root.filePath }

    func submit() {
        guard let command else { return }
        if command.isRunning {
            guard let run = output?.live else {
                host.actionError = "This command is still connecting."
                return
            }
            host.send(.terminal(action: .input, workspaceID: workspaceID, commandID: commandID,
                                runID: run.runID, data: draft + "\r"))
            draft = ""
            return
        }
        let script = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !script.isEmpty else { return }
        remember(script)
        draft = ""
        host.run(commandID, in: workspaceID, script: script)
    }

    /// Keeps a one-off script that ran, typed here or in a chat, to recall.
    func remember(_ script: String) {
        if history.last != script { history.append(script) }
        recalled = nil
    }

    func press(_ key: CommandKey) {
        guard let output, let run = output.live else { return }
        host.send(.terminal(action: .input, workspaceID: workspaceID, commandID: commandID,
                            runID: run.runID, data: key.text(applicationCursorKeys: output.usesApplicationCursorKeys)))
    }

    func clear() {
        if let run = output?.live, command?.isRunning == true {
            host.send(.terminal(action: .clear, workspaceID: workspaceID, commandID: commandID, runID: run.runID))
        } else {
            host.send(.command(workspaceID: workspaceID, commandID: commandID, action: .clear))
        }
    }

    /// Shows the previous one-off script in place of the draft.
    func recallPrevious() {
        guard !history.isEmpty else { return }
        if recalled == nil { draftBeforeRecall = draft }
        let index = max((recalled ?? history.count) - 1, 0)
        recalled = index
        draft = history[index]
    }

    /// Shows the next one-off script, or the draft after the last one.
    func recallNext() {
        guard let index = recalled else { return }
        if index + 1 < history.count {
            recalled = index + 1
            draft = history[index + 1]
        } else {
            recalled = nil
            draft = draftBeforeRecall
        }
    }
}
