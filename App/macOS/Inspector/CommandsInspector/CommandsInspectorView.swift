import SwiftUI

/// A project's saved commands, which run on its host, with the selected one's
/// output and input beside the list while expanded. In the inspector they
/// take turns, the output first once one is selected. Adding one, and what
/// the output shown can do, are in the toolbar.
struct CommandsInspectorView: View {
    @Bindable var project: Project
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
                    .moveDisabled(!command.canRun)
                    .tag(command.id)
                    .listRowSeparator(.hidden)
            }
            .onMove { source, destination in
                guard let index = source.first else { return }
                let command = project.commands[index]
                project.send(.move(toIndex: destination > index ? destination - 1 : destination), to: command)
            }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if project.commands.isEmpty {
                ContentUnavailableView("No Commands", systemImage: "terminal",
                                       description: Text("Add one with + in the toolbar."))
            }
        }
    }

    private var console: some View {
        Group {
            if let id = project.selectedCommand,
               let command = project.commands.first(where: { $0.id == id }) {
                CommandConsoleView(command: command, console: project.console(for: command), project: project, tab: tab)
                    .id(command.id)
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
