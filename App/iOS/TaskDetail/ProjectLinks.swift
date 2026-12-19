import SwiftUI

/// The places a task's project opens, in the Mac inspector's order: its
/// files and source control use the project scope. Commands use the chat's
/// checkout. Search stays hidden for now. It belongs between
/// Source Control and Commands when it returns.
struct ProjectLinks: View {
    let workspace: WorkspaceRef
    let taskID: String
    var hasRunningCommands = false

    var body: some View {
        NavigationLink(value: Route.files(workspace)) {
            Label("Files", systemImage: "folder")
        }
        NavigationLink(value: Route.sourceControl(workspace)) {
            Label("Changes", systemImage: "arrow.triangle.branch")
        }
        NavigationLink(value: Route.commands(workspace, taskID: taskID)) {
            Label("Commands", systemImage: hasRunningCommands ? "terminal.fill" : "terminal")
        }
    }
}
