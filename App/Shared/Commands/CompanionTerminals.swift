import Foundation

/// The Mac announces runs, preserves one-off history and records exit status.
/// Each visible console observes its own T3 stream until the view goes away.
struct CompanionTerminals {
    private var screens: [HostTopic: WireCommandOutput] = [:]

    mutating func subscribe(_ workspace: UUID, _ command: UUID) {
        let topic = HostTopic.commandOutput(workspaceID: workspace, commandID: command)
        if screens[topic] == nil { screens[topic] = WireCommandOutput() }
    }

    mutating func unsubscribe(_ workspace: UUID, _ command: UUID, send: (T3Action) -> Void) {
        let topic = HostTopic.commandOutput(workspaceID: workspace, commandID: command)
        if let run = screens.removeValue(forKey: topic)?.live {
            send(.terminal(action: .detach, workspaceID: workspace, commandID: command, runID: run.runID))
        }
    }

    mutating func follow(_ workspace: UUID, _ command: UUID, _ snapshot: WireCommandOutput,
                         send: (T3Action) -> Void) -> HostEvent? {
        let topic = HostTopic.commandOutput(workspaceID: workspace, commandID: command)
        guard let previous = screens[topic] else { return nil }
        if let old = previous.live, old.runID != snapshot.live?.runID {
            send(.terminal(action: .detach, workspaceID: workspace, commandID: command, runID: old.runID))
        }
        var output = snapshot
        if let run = snapshot.live {
            if previous.live == run { return nil }
            output.lines = run.prefix
            send(.terminal(action: .resume, workspaceID: workspace, commandID: command, runID: run.runID, pid: run.pid))
        }
        screens[topic] = output
        return .commandOutput(workspaceID: workspace, commandID: command, output: output)
    }

    mutating func receive(_ update: TerminalUpdate) -> HostEvent? {
        let topic = HostTopic.commandOutput(workspaceID: update.workspaceID, commandID: update.commandID)
        guard var screen = screens[topic], var run = screen.live, run.runID == update.runID else { return nil }
        screen.receive(update, prefix: &run.prefix)
        screen.live = run
        screens[topic] = screen
        return .commandOutput(workspaceID: update.workspaceID, commandID: update.commandID, output: screen)
    }
}
