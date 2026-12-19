import Foundation

extension HostClient {
    func run(_ commandID: UUID, in workspaceID: UUID, taskID: String) async throws -> UUID {
        let action = CommandAction.run(taskID: taskID, activeCommandID: activeTerminalByTask[taskID])
        guard case .command(let id) = try await request(.command(workspaceID: workspaceID, commandID: commandID, action: action)) else {
            throw HostClientError.unexpectedReply
        }
        return id
    }

    func newTerminal(in workspaceID: UUID, taskID: String, script: String? = nil) async throws -> UUID {
        let action = WorkspaceAction.newTerminal(taskID: taskID, script: script)
        guard case .command(let id) = try await request(.workspace(id: workspaceID, action: action)) else {
            throw HostClientError.unexpectedReply
        }
        return id
    }

    func stop(_ command: WireCommand, in workspaceID: UUID) {
        send(.command(workspaceID: workspaceID, commandID: command.id, action: .stop))
    }
}
