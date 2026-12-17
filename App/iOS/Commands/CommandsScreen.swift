import SwiftUI

struct CommandsScreen: View {
    let host: HostClient
    let workspaceID: UUID

    private var commands: [WireCommand]? { host.commands[workspaceID] }
    private var workspaceRef: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }

    var body: some View {
        List {
            ForEach(commands ?? []) { command in
                NavigationLink(value: Route.command(workspaceRef, commandID: command.id)) {
                    CommandRow(command: command) { host.toggle(command, in: workspaceID) }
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
        .projectScopeTitle(host: host, workspaceID: workspaceID, placeholder: "Commands")
        .task(id: workspaceID) {
            await host.follow(.commands(workspaceID: workspaceID))
        }
    }
}
