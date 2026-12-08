import SwiftUI

/// A repository's line in the Changes tab, over its files: a chevron
/// hiding them, its name, its branch, which switches it, what the files
/// shown add and remove, the commits it's ahead and behind, and its actions.
/// Dimmed when there's nothing to show.
struct RepositoryChangesHeader: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    /// What the files shown add and remove in all, when that's known.
    let lines: GitLineCounts?
    let isLoading: Bool
    let hasChanges: Bool
    @Binding var isCollapsed: Bool
    @State private var showsCommit = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isCollapsed.toggle()
            } label: {
                HStack(spacing: 6) {
                    DisclosureChevron(isExpanded: !isCollapsed)
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(status.name)
                        .font(.headline)
                        .foregroundStyle(hasChanges ? .primary : .secondary)
                        .lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
            branchMenu
            Spacer(minLength: 4)
            if isLoading {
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
            if status.isDirty {
                Button("Commit…") { showsCommit = true }
                    .controlSize(.small)
                    .fixedSize()
                    .popover(isPresented: $showsCommit, arrowEdge: .bottom) {
                        GitCommitPopover(state: state, status: status, isPresented: $showsCommit)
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
        .disabled(isLocked)
        .help(isLocked ? "This chat’s worktree keeps its branch" : "Switch Branch")
    }
}

/// The commits a repository has to push and pull, as `↑2 ↓1`, pushing on
/// click, or pulling when there's nothing to push. Hidden when in step.
private struct SyncCountsButton: View {
    let model: SourceControl
    let status: GitRepositoryStatus

    var body: some View {
        let ahead = status.unpushedCommits.count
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
        }
    }
}

private extension GitRepositoryStatus {
    var pushTitle: String { Self.title("Push", unpushedCommits.count) }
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
        let worktrees = repository.worktrees.filter { !$0.isMain && !$0.isBare }
        // A branch checked out in a linked worktree is listed as that worktree.
        let branches = repository.localBranches.filter { branch in !worktrees.contains { $0.branch == branch } }
        let current = repository.worktrees.first { $0.isCurrent && !$0.isMain }

        Section("Branches") {
            ForEach(branches, id: \.self) { branch in
                Toggle(branch, isOn: Binding(
                    get: { current == nil && repository.branchName == branch },
                    set: { _ in Task { await project.git.model.selectBranch(branch, in: repository) } }
                ))
            }
        }
        if !worktrees.isEmpty {
            Section("Worktrees") {
                ForEach(worktrees, id: \.path) { worktree in
                    Toggle(worktree.branch ?? "(detached)", isOn: Binding(
                        get: { current?.path == worktree.path },
                        set: { _ in if !worktree.isCurrent { project.git.activateWorktree(worktree, in: repository) } }
                    ))
                }
            }
        }
    }
}

/// A repository's other actions: its branches and history, syncing with its
/// remote, staging or discarding every change, and changing its latest commit.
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
        Button("History…", systemImage: "clock.arrow.circlepath") {
            state.commitLogRepository = status
        }

        Divider()
        Button(status.pushTitle, systemImage: "arrow.up") {
            Task { await model.push(status) }
        }
        .disabled(status.branchName == nil || (status.unpushedCommits.isEmpty && status.hasTrackingBranch))
        Button(status.pullTitle, systemImage: "arrow.down") {
            Task { await model.pull(status) }
        }
        .disabled(status.remoteAheadCount == 0)
        Button("Fetch", systemImage: "arrow.clockwise") {
            Task { await model.fetch(status) }
        }

        Divider()
        Button("Stage All", systemImage: "tray.and.arrow.down") {
            Task { await model.stage(status.unstagedFiles, in: status) }
        }
        .disabled(status.unstagedFiles.isEmpty)
        Button("Unstage All", systemImage: "tray.and.arrow.up") {
            Task { await model.unstage(status.stagedFiles, in: status) }
        }
        .disabled(status.stagedFiles.isEmpty)
        Button("Discard All…", systemImage: "arrow.uturn.backward", role: .destructive) {
            model.prompt = .discard(nil, status)
        }
        .disabled(!status.isDirty)

        if let latest = status.unpushedCommits.first {
            Divider()
            Button("Rename Last Commit…", systemImage: "pencil") {
                state.renameCommitMessage = latest.message
                state.renameCommitRepository = status
            }
            Button("Undo Last Commit", systemImage: "arrow.uturn.backward") {
                state.undoCommitRepository = status
            }
            .disabled(status.isDirty)
        }
    }
}

/// Commits a repository's changes: its staged files, or every change when
/// none are staged, which the popover says before it commits.
private struct GitCommitPopover: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    @Binding var isPresented: Bool
    @State private var isCommitting = false

    private var checkout: URL { status.repositoryRootURL }

    private var message: Binding<String> {
        Binding { state.commitMessages[checkout] ?? "" } set: { state.commitMessages[checkout] = $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Commit message", text: message, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { isPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("Commit", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isCommitting || message.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 320)
    }

    /// What committing takes.
    private var summary: String {
        let staged = status.stagedFiles.count
        if staged > 0 {
            return "Commits the \(staged) staged \(staged == 1 ? "file" : "files")."
        }
        let changed = status.unstagedFiles.count
        return "Nothing is staged, so this commits all \(changed) changed \(changed == 1 ? "file" : "files")."
    }

    private func commit() {
        let text = message.wrappedValue
        isCommitting = true
        Task {
            let committed = await state.commit(message: text, in: state.status(at: checkout) ?? status)
            isCommitting = false
            guard committed else { return }
            // Keep a message edited meanwhile.
            if state.commitMessages[checkout] == text { state.commitMessages[checkout] = nil }
            isPresented = false
        }
    }
}
