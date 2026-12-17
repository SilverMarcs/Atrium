import SwiftUI

struct RepositoryChangesScreen: View {
    @State private var source: SourceControl
    /// The `ProjectFolder.key` of the folder shown.
    let folder: URL
    @State private var commitSnapshot: GitRepositoryStatus?
    @State private var showingNewBranch = false
    @State private var newBranchName = ""

    init(host: HostClient, workspaceID: UUID, folder: URL) {
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        self.folder = folder
    }

    private var status: GitRepositoryStatus? { source.scope.folder(folder)?.status }

    var body: some View {
        let status = status
        SourceControlChangesList(source: source, status: status) { commitSnapshot = status }
            .refreshable {
                if let status { await source.refresh(status) }
            }
            .projectScopeTitle(source, folder: folder, placeholder: "Changes") {
                showingNewBranch = true
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    SourceControlActionsMenu(source: source, status: status) { commitSnapshot = status }
                }
            }
            .sheet(item: $commitSnapshot) { snapshot in
                CommitChangesView(source: source, status: snapshot)
            }
            .alert("New Branch", isPresented: $showingNewBranch) {
                TextField("Branch name", text: $newBranchName)
                Button("Create", action: createBranch)
                Button("Cancel", role: .cancel) { newBranchName = "" }
            } message: {
                Text("Create a branch from “\(status?.branchName ?? "HEAD")”.")
            }
    }

    private func createBranch() {
        let name = newBranchName
        newBranchName = ""
        guard let status else { return }
        Task { await source.createBranch(named: name, in: status) }
    }
}
