import SwiftUI

struct SourceControlActionsMenu: View {
    let source: SourceControl
    let status: GitRepositoryStatus?
    let onCommit: () -> Void

    var body: some View {
        Menu {
            if let status {
                Button(status.hasTrackingBranch ? "Push" : "Publish Branch…", systemImage: "arrow.up") {
                    Task { await source.push(status) }
                }
                .disabled(!status.canPush)
                Button("Pull", systemImage: "arrow.down") { Task { await source.pull(status) } }
                    .disabled(!status.hasTrackingBranch)
                Divider()
                Button("Commit…", systemImage: "checkmark", action: onCommit)
                    .disabled(!status.canCommit)
                let removable = status.worktrees.filter { $0.deletionUnavailableReason == nil }
                if !removable.isEmpty && !source.scope.isLocked(status) {
                    Menu("Remove Worktree", systemImage: "folder.badge.minus") {
                        ForEach(removable, id: \.path) { worktree in
                            Button(worktree.displayName, role: .destructive) {
                                source.prompt = .removeWorktree(worktree, status)
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Actions", systemImage: "point.topleft.down.curvedto.point.bottomright.up.fill")
        }
        .disabled(status == nil || source.isBusy)
    }
}
