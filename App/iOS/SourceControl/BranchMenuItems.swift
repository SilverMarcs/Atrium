import SwiftUI

/// The title menu of a project's pages: the branches and linked worktrees of
/// the repository shown, a new branch, and the project's other folders when
/// it has more than one: in a Folder submenu beside branches, or as the menu
/// itself when there's no branch to pick.
struct BranchMenuItems: View {
    @Bindable var source: SourceControl
    /// The repository shown, or nil for a plain folder or one a task's worktree locks.
    let status: GitRepositoryStatus?
    var onNewBranch: (() -> Void)?
    /// Whether the project's other folders are offered too.
    var showsFolders = true

    /// New Branch stays out of the menu for now.
    private static let showsNewBranch = false

    /// Whether there's another branch, worktree or folder to pick.
    static func hasChoices(in status: GitRepositoryStatus?, folderCount: Int) -> Bool {
        folderCount > 1 || status.map { status in status.localBranches.contains { $0 != status.branchName } } ?? false
    }

    var body: some View {
        let linkedBranches = Set(status?.worktrees.filter { !$0.isMain && !$0.isBare }.compactMap(\.branch) ?? [])
        let localBranches = status?.localBranches ?? []
        let branches = localBranches.filter { !linkedBranches.contains($0) }
        let worktrees = localBranches.filter { linkedBranches.contains($0) }
        let hasBranchItems = !localBranches.isEmpty || (status != nil && Self.showsNewBranch && onNewBranch != nil)

        if let status {
            ForEach(branches, id: \.self) { branch in
                BranchMenuItem(source: source, status: status, branch: branch, isWorktree: false)
            }

            if !branches.isEmpty && !worktrees.isEmpty {
                Divider()
            }

            ForEach(worktrees, id: \.self) { branch in
                BranchMenuItem(source: source, status: status, branch: branch, isWorktree: true)
            }

            if Self.showsNewBranch, let onNewBranch {
                if !branches.isEmpty || !worktrees.isEmpty {
                    Divider()
                }
                Button("New Branch…", systemImage: "plus", action: onNewBranch)
            }
        }

        if showsFolders && source.scope.pickableFolderCount > 1 {
            if hasBranchItems {
                Divider()
                Menu("Folder", systemImage: "folder") { FolderPicker(scope: source.scope) }
            } else {
                // Nothing else to pick, as for a task's worktrees or a plain
                // folder: the folders are the menu, without a submenu to open first.
                FolderPicker(scope: source.scope)
            }
        }
    }
}
