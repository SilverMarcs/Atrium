import SwiftUI

/// The title menu of a project's pages: the branches and linked worktrees of
/// the repository shown, a new branch, and the project's other folders when
/// it has more than one: in a Folder submenu beside branches, or as the menu
/// itself when there's no branch to pick.
struct BranchMenuItems: View {
    let source: SourceControl
    /// The repository shown, or nil for a plain folder or one a task's worktree locks.
    let status: GitRepositoryStatus?
    var onNewBranch: (() -> Void)?
    /// Whether the project's other folders are offered too.
    var showsFolders = true

    /// Whether there's another branch, worktree or folder to pick.
    static func hasChoices(in status: GitRepositoryStatus?, folderCount: Int) -> Bool {
        folderCount > 1 || status.map { status in
            status.localBranches.contains { $0 != status.branchName } || status.worktrees.contains { !$0.isCurrent }
        } ?? false
    }

    var body: some View {
        let worktrees = status?.selectableWorktrees ?? []
        let branches = status?.selectableBranches ?? []
        let hasBranchItems = !branches.isEmpty || !worktrees.isEmpty || onNewBranch != nil

        if let status {
            ForEach(branches, id: \.self) { branch in
                Toggle(isOn: Binding(
                    get: { status.branchName == branch },
                    set: { if $0 { Task { await source.selectBranch(branch, in: status) } } }
                )) {
                    Label(branch, systemImage: "arrow.triangle.branch")
                }
            }

            if !branches.isEmpty && !worktrees.isEmpty {
                Divider()
            }

            ForEach(worktrees, id: \.path) { worktree in
                Toggle(isOn: Binding(
                    get: { worktree.isCurrent },
                    set: { if $0 { source.selectWorktree(worktree, in: status) } }
                )) {
                    Label(worktree.branch ?? worktree.displayName, systemImage: "folder")
                }
            }

            if let onNewBranch {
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
