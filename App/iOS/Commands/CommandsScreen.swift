import SwiftUI

struct CommandsScreen: View {
    let host: HostClient
    let workspaceID: UUID
    let taskID: String
    @Environment(\.openCommand) private var openCommand

    private var commands: [WireCommand]? {
        host.commands[workspaceID]?.filter { $0.taskID == nil || $0.taskID == taskID }
    }
    private var workspaceRef: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }

    var body: some View {
        List {
            ForEach(commands ?? []) { command in
                if command.canRun {
                    CommandRow(command: command) {
                        Task {
                            do {
                                let id = try await host.run(command.id, in: workspaceID, taskID: taskID)
                                openCommand(workspaceRef, id)
                            } catch { host.actionError = error.localizedDescription }
                        }
                    }
                    .disabled(TaskDraft.isDraftID(taskID))
                } else {
                    NavigationLink(value: Route.command(workspaceRef, commandID: command.id)) {
                        CommandRow(command: command) { host.stop(command, in: workspaceID) }
                    }
                }
            }
        }
        .contentMargins(.top, 10)
        .overlay {
            if commands == nil {
                ProgressView()
                    .controlSize(.large)
            } else if commands?.isEmpty == true {
                ContentUnavailableView(
                    "No Commands",
                    systemImage: "terminal",
                    description: Text("Add commands in the Commands inspector on \(host.name).")
                )
            }
        }
        .toolbar {
            if !TaskDraft.isDraftID(taskID) {
                Button("New Terminal", systemImage: "plus") {
                    Task {
                        do {
                            let id = try await host.newTerminal(in: workspaceID, taskID: taskID)
                            openCommand(workspaceRef, id)
                        } catch { host.actionError = error.localizedDescription }
                    }
                }
            }
        }
        .projectScopeTitle(host: host, workspaceID: workspaceID, placeholder: "Commands")
        .task(id: workspaceID) {
            await host.follow(.commands(workspaceID: workspaceID))
        }
    }
}
