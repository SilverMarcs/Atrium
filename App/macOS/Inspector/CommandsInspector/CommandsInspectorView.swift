import SwiftUI

/// A project's saved commands, which run on its host, with the selected one's
/// output and input beside the list while expanded. In the inspector they
/// take turns, the output first once one is selected. Adding one, and what
/// the output shown can do, are in the toolbar.
struct CommandsInspectorView: View {
    @Bindable var project: Project
    /// The chat shown: only its own background shells are listed.
    let item: HostTask
    @Bindable var tab: CommandsTab
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 220) {
            list
        } detail: {
            console
        }
        .sheet(item: $tab.editing) { editing in
            CommandEntrySheet(project: project, command: editing.command)
        }
    }

    /// Side by side, the list selects the command whose output shows beside
    /// it; taking turns, none, so a click on any shows its output.
    private var list: some View {
        List(selection: Binding {
            isExpanded ? project.selectedCommand : nil
        } set: { selection in
            guard let selection else { return }
            project.selectedCommand = selection
            tab.showsDetail = true
        }) {
            ForEach(project.commands) { command in
                CommandEntryRow(command: command, project: project) { tab.editing = .edit(command) }
                    .tag(Project.CommandSelection.command(command.id))
                    .listRowSeparator(.hidden)
            }
            .onMove { source, destination in
                guard let index = source.first else { return }
                let command = project.commands[index]
                project.send(.move(toIndex: destination > index ? destination - 1 : destination), to: command)
            }
            if !item.task.backgroundSessions.isEmpty {
                // A plain row rather than a Section header, which draws a
                // divider under itself.
                Text("Background")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, project.commands.isEmpty ? 0 : 10)
                    .accessibilityAddTraits(.isHeader)
                    .listRowSeparator(.hidden)
                ForEach(item.task.backgroundSessions) { session in
                    BackgroundSessionRow(session: session, provider: item.host.info(of: session.provider)) { item.host.stop(session) }
                        .tag(Project.CommandSelection.background(session.id))
                        .listRowSeparator(.hidden)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if project.commands.isEmpty && item.task.backgroundSessions.isEmpty {
                ContentUnavailableView("No Commands", systemImage: "terminal",
                                       description: Text("Add one with + in the toolbar."))
            }
        }
    }

    private var console: some View {
        Group {
            if case .command(let id) = project.selectedCommand,
               let command = project.commands.first(where: { $0.id == id }) {
                CommandConsoleView(command: command, console: project.console(for: command), project: project, tab: tab)
                    .id(command.id)
            } else if case .background(let id) = project.selectedCommand,
                      let session = item.task.backgroundSessions.first(where: { $0.id == id }) {
                BackgroundSessionOutputView(session: session, project: project)
                    .id(session.id)
            } else {
                ContentUnavailableView("No Command Selected", systemImage: "terminal")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The command sheet being shown: a new command, or one being edited.
enum CommandEditing: Identifiable {
    case new
    case edit(WireCommand)

    var id: UUID? { command?.id }

    var command: WireCommand? {
        if case .edit(let command) = self { command } else { nil }
    }
}
