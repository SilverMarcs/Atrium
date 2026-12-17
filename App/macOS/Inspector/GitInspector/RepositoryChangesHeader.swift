import SwiftUI

/// A repository's line in the Changes tab, over its files: its name, its
/// branch, which switches it, what the files shown add and remove, the
/// commits it's ahead and behind, and its actions. Dimmed when there's
/// nothing to show.
struct RepositoryChangesHeader: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    @State private var commitSnapshot: GitRepositoryStatus?

    var body: some View {
        let summary = state.summary(of: status)
        let lines = summary.lines
        let hasChanges = summary.hasChanges
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(status.name)
                    .font(.headline)
                    .foregroundStyle(hasChanges ? .primary : .secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            branchMenu
            Spacer(minLength: 4)
            if summary.isLoading {
                ProgressView()
                    .controlSize(.small)
            } else if let lines, !lines.isEmpty {
                LineCounts(added: lines.added, removed: lines.removed)
                    .font(.callout)
            } else if !hasChanges && status.isSynced {
                // The sync counts say enough on their own.
                Text("No Changes")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
            SyncCountsButton(model: state.model, status: status)
            if !status.files.isEmpty {
                Button("Commit…") { commitSnapshot = status }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!status.canCommit || state.model.isBusy)
                    .popover(item: $commitSnapshot, arrowEdge: .bottom) { snapshot in
                        CommitChangesView(source: state.model, status: snapshot)
                    }
            }
            GitRepositoryMenu(state: state, status: status)
        }
        .padding(.vertical, 2)
    }

    /// The branch, switching the repository to another branch or worktree,
    /// unless a task's worktree keeps the one its agent gave it.
    private var branchMenu: some View {
        let isLocked = state.project.scope.isLocked(status)
        return Menu {
            BranchItems(project: state.project, repository: status)
        } label: {
            Text(status.shownBranch)
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(isLocked || state.model.isBusy)
        .help(isLocked ? "This chat’s worktree keeps its branch" : "Switch Branch")
    }
}

/// The commits a repository has to push and pull, as `↑2 ↓1`, pushing on
/// click, or pulling when there's nothing to push. Hidden when in step.
private struct SyncCountsButton: View {
    let model: SourceControl
    let status: GitRepositoryStatus

    var body: some View {
        let ahead = status.aheadCount
        let behind = status.remoteAheadCount
        if !status.isSynced {
            Button {
                Task { if ahead > 0 { await model.push(status) } else { await model.pull(status) } }
            } label: {
                HStack(spacing: 6) {
                    if ahead > 0 { Text("\(Image(systemName: "arrow.up"))\(ahead)") }
                    if behind > 0 { Text("\(Image(systemName: "arrow.down"))\(behind)") }
                }
                .font(.callout)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(ahead > 0 ? status.pushTitle : status.pullTitle)
            .disabled(model.isBusy || (ahead > 0 ? !status.canPush : !status.hasTrackingBranch))
        }
    }
}

private extension GitRepositoryStatus {
    var pushTitle: String { hasTrackingBranch ? Self.title("Push", aheadCount) : "Publish Branch…" }
    var pullTitle: String { Self.title("Pull", remoteAheadCount) }

    /// "Push 2 Commits", or just "Push" when there's none.
    private static func title(_ action: String, _ count: Int) -> String {
        count > 0 ? "\(action) \(count) \(count == 1 ? "Commit" : "Commits")" : action
    }
}

/// A repository's branches and linked worktrees, checked where it shows.
/// Picking one shows the repository there.
private struct BranchItems: View {
    let project: Project
    let repository: GitRepositoryStatus

    var body: some View {
        let worktrees = repository.selectableWorktrees
        let branches = repository.selectableBranches

        Section("Branches") {
            ForEach(branches, id: \.self) { branch in
                Toggle(branch, isOn: Binding(
                    get: { repository.branchName == branch },
                    set: { _ in Task { await project.git.model.selectBranch(branch, in: repository) } }
                ))
            }
        }
        if !worktrees.isEmpty {
            Section("Worktrees") {
                ForEach(worktrees, id: \.path) { worktree in
                    Toggle(worktree.branch ?? worktree.displayName, isOn: Binding(
                        get: { worktree.isCurrent },
                        set: { _ in if !worktree.isCurrent { project.git.model.selectWorktree(worktree, in: repository) } }
                    ))
                }
            }
        }
    }
}

private struct GitRepositoryMenu: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus

    private var model: SourceControl { state.model }

    var body: some View {
        Menu {
            Group { items }
                .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .disabled(model.isBusy)
    }

    @ViewBuilder
    private var items: some View {
        // A task's worktree keeps the branch its agent gave it.
        if !state.project.scope.isLocked(status) {
            Button("New Branch…", systemImage: "plus") {
                state.newBranchName = ""
                state.newBranchRepository = status
            }
            Button("Branches…", systemImage: "list.bullet.indent") {
                state.branchListSnapshot = status
            }
        }
        Button("Branch Commits…", systemImage: "clock.arrow.circlepath") {
            state.commitLogRepository = status
        }

        Divider()
        Button(status.pushTitle, systemImage: "arrow.up") {
            Task { await model.push(status) }
        }
        .disabled(!status.canPush)
        Button(status.pullTitle, systemImage: "arrow.down") {
            Task { await model.pull(status) }
        }
        .disabled(!status.hasTrackingBranch)
    }
}
