import SwiftUI

/// The places a task's project opens, in the Mac inspector's order: its
/// files, source control, search and commands, each in the checkout the
/// project's scope shows. Search stays hidden for now; it belongs between
/// Source Control and Commands when it returns.
struct ProjectLinks: View {
    let workspace: WorkspaceRef
    let taskID: String
    /// Filled while a command or agent background session is running.
    var hasRunningCommands = false

    var body: some View {
        NavigationLink(value: Route.files(workspace)) {
            Label("Files", systemImage: "folder")
        }
        NavigationLink(value: Route.sourceControl(workspace)) {
            Label("Source Control", systemImage: "arrow.triangle.branch")
        }
        NavigationLink(value: Route.commands(workspace, taskID: taskID)) {
            Label("Commands", systemImage: hasRunningCommands ? "terminal.fill" : "terminal")
        }
    }
}
