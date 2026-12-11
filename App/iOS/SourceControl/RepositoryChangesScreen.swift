import SwiftUI

/// One repository's source control: its history and its review against
/// the branch it left, then its unpushed commits, staged and working
/// changes, each shown only when non-empty, with what the changes add and
/// remove and the commits it's ahead and behind under the title. The list and toolbars
/// stay in place while loading, so only the list's contents change when the
/// status arrives. The title menu switches branches; the actions menu
/// commits and runs remote operations.
struct RepositoryChangesScreen: View {
    @State private var source: SourceControl
    /// The `ProjectFolder.key` of the folder shown.
    let folder: URL
    @State private var commitMessage = ""
    @State private var showingCommit = false
    @State private var showingNewBranch = false
    @State private var newBranchName = ""

    init(host: HostClient, workspaceID: UUID, folder: URL) {
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        self.folder = folder
    }

    private var status: GitRepositoryStatus? { source.scope.folder(folder)?.status }

    var body: some View {
        let status = status
        SourceControlChangesList(source: source, status: status) { showingCommit = true }
            .refreshable {
                if let status { await source.fetch(status) }
            }
            .projectScopeTitle(source, folder: folder, placeholder: "Source Control") {
                showingNewBranch = true
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SourceControlActionsMenu(source: source, status: status) { showingCommit = true }
                }
            }
            .alert("Commit", isPresented: $showingCommit) {
                TextField("Commit message", text: $commitMessage)
                Button("Commit", action: commit)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Commit the staged changes to “\(status?.branchName ?? "HEAD")”.")
            }
            .alert("New Branch", isPresented: $showingNewBranch) {
                TextField("Branch name", text: $newBranchName)
                Button("Create", action: createBranch)
                Button("Cancel", role: .cancel) { newBranchName = "" }
            } message: {
                Text("Create a branch from “\(status?.branchName ?? "HEAD")”.")
            }
    }

    private func commit() {
        guard let status else { return }
        let message = commitMessage
        Task {
            // Keep the message when the commit fails, or when it was edited meanwhile.
            guard await source.commit(message: message, in: status), commitMessage == message else { return }
            commitMessage = ""
        }
    }

    private func createBranch() {
        let name = newBranchName
        newBranchName = ""
        guard let status else { return }
        Task { await source.createBranch(named: name, in: status) }
    }
}
