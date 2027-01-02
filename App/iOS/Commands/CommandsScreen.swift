import SwiftUI

/// The project's saved commands on its host, and the background shells of the
/// chat it opened from. Each runs there in the checkout the project's other
/// pages show, and opens to its output and input.
struct CommandsScreen: View {
    let host: HostClient
    let workspaceID: UUID
    let taskID: String

    private var commands: [WireCommand]? { host.commands[workspaceID] }
    private var backgroundSessions: [WireBackgroundSession] { host.task(taskID)?.backgroundSessions ?? [] }
    private var workspaceRef: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }

    var body: some View {
        List {
            ForEach(commands ?? []) { command in
                NavigationLink(value: Route.command(workspaceRef, commandID: command.id)) {
                    CommandRow(command: command) { host.toggle(command, in: workspaceID) }
                }
            }
            if !backgroundSessions.isEmpty {
                Section("Background") {
                    ForEach(backgroundSessions) { session in
                        NavigationLink(value: Route.backgroundSession(workspaceRef, taskID: taskID, sessionID: session.id)) {
                            BackgroundSessionRow(session: session, provider: host.info(of: session.provider)) { host.stop(session) }
                        }
                    }
                }
            }
        }
        .contentMargins(.top, 10)
        .overlay {
            if commands == nil && backgroundSessions.isEmpty {
                ProgressView()
                    .controlSize(.large)
            } else if commands?.isEmpty == true && backgroundSessions.isEmpty {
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

private struct BackgroundSessionRow: View {
    let session: WireBackgroundSession
    let provider: AgentProviderInfo
    let stop: () -> Void

    var body: some View {
        LabeledContent {
            if session.canStop {
                Button("Stop", systemImage: "stop.fill", action: stop)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.red)
                    .buttonStyle(.borderless)
            }
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(session.title)
                        .lineLimit(1)
                    ProgressView()
                }
            } icon: {
                ProviderIcon(provider: provider)
            }
        }
    }
}
