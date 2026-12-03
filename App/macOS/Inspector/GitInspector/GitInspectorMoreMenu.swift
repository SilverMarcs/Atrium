import SwiftUI

/// The Git tab's other actions, inside the commit bar: branches, the
/// commit log and reviewing the branch's changes. The branch itself is switched at the inspector's foot.
struct GitInspectorMoreMenu: View {
    @Bindable var state: GitInspectorState

    private var snapshot: GitRepositoryStatus? { state.currentSnapshot }

    var body: some View {
        Menu {
            // A task's worktree keeps the branch its agent gave it.
            if !(snapshot.map(state.project.scope.isLocked) ?? false) {
                Button {
                    state.newBranchName = ""
                    state.showNewBranchSheet = true
                } label: {
                    Label("New Branch", systemImage: "plus")
                }

                Button {
                    state.branchListSnapshot = snapshot
                } label: {
                    Label("Branches…", systemImage: "list.bullet.indent")
                }
                .disabled(snapshot == nil)

                Divider()
            }

            Button {
                state.showCommitLogSheet = true
            } label: {
                Label("Commit Log", systemImage: "clock.arrow.circlepath")
            }
            .disabled(snapshot == nil)

            Button {
                guard let snapshot else { return }
                state.showReview(GitReview.Target(subject: .branch(head: nil), repository: snapshot.repositoryRootURL))
            } label: {
                Label("Review Changes", systemImage: "text.magnifyingglass")
            }
            .disabled(snapshot == nil)

            Divider()

            Button {
                state.fetch()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }
}
