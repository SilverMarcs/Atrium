import Foundation

extension HostClient {
    /// Runs one of a project's commands in the checkout the project shows,
    /// restarting it if it's running; `script` runs once in place of its own.
    func run(_ commandID: UUID, in workspaceID: UUID, script: String? = nil) {
        let directory = scope(for: workspaceID).root.filePath
        send(.command(workspaceID: workspaceID, commandID: commandID, action: .run(directory: directory, script: script)))
    }

    /// One of the project's terminals that isn't running anything, or a new one.
    /// - Returns: The terminal's command ID.
    func idleTerminal(in workspaceID: UUID) async throws -> UUID {
        guard case .command(let id) = try await request(.workspace(id: workspaceID, action: .idleTerminal)) else {
            throw HostClientError.unexpectedReply
        }
        return id
    }

    /// Stops a running command, or runs one that isn't.
    func toggle(_ command: WireCommand, in workspaceID: UUID) {
        if command.isRunning {
            send(.command(workspaceID: workspaceID, commandID: command.id, action: .stop))
        } else {
            run(command.id, in: workspaceID)
        }
    }

    /// Stops an agent's background shell, which its agent hears as a failed command.
    func stop(_ session: WireBackgroundSession) {
        send(.task(id: session.taskID, action: .stopBackgroundSession(id: session.id)))
    }
}
