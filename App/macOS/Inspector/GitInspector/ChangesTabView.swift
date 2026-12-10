import SwiftUI
import UniformTypeIdentifiers

/// The Changes tab: the project's folders (the task's when it touched some)
/// as a list, with the changes of the one picked in it beside it while
/// expanded, or the two taking turns in the inspector. A repository's
/// changes are its line, with its branch and actions, and its changed
/// files' diffs stacked below, as the scope menu in the toolbar picks.
/// A project with just one folder shows its changes alone.
struct ChangesTabView: View {
    @Bindable var tab: ChangesTab
    @Bindable var state: GitInspectorState

    private var diffs: FileDiffStackModel { state.diffs }

    var body: some View {
        // Sheets and alerts hang off this stable container: removing the
        // view presenting one mid-presentation crashes AppKit.
        Group {
            let folders = state.listedFolders
            if state.model.repositories == nil {
                ProgressView()
            } else if state.listsFolders {
                ListDetailLayout(showsDetail: $tab.showsDetail, listWidth: 200) {
                    RepositoryList(tab: tab, state: state, folders: folders)
                } detail: {
                    detail(tab.shown(in: state))
                }
            } else {
                detail(folders.first)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Here rather than on the changes shown: the list says what each
        // repository has under the scope too.
        .task(id: ReviewTrigger(scope: state.scope, repositories: state.listedRepositories)) {
            await state.loadReviews()
        }
        .task(id: state.listedRepositories.map(\.branchName)) {
            for status in state.listedRepositories where status.branchName != nil {
                await state.model.fetchIfStale(status)
            }
        }
        // Initially too: the project's diffs outlast this view, and the
        // repositories may have changed while it was away.
        .onChange(of: state.model.repositories, initial: true) {
            diffs.update(state.model.repositories ?? [])
        }
        // A repository's branch or commit, picked from the scope menu or a
        // commit, shows in the list's place, as the folder shown.
        .onChange(of: state.scope.repository) { _, checkout in
            if checkout != nil { tab.showsDetail = true }
        }
        .safeAreaBar(edge: .bottom) {
            VStack {
                if let message = state.model.successMessage {
                    SuccessBanner(message: message) {
                        if state.model.successMessage == message { state.model.successMessage = nil }
                    }
                    .transition(.move(edge: .bottom))
                    .padding()
                }
            }
            .animation(.easeInOut(duration: 0.2), value: state.model.successMessage)
        }
        .sheet(item: $state.commitLogRepository) { repository in
            GitCommitLogSheet(state: state, repository: repository)
        }
        .sheet(item: $state.branchListSnapshot) { snapshot in
            GitBranchListSheet(snapshot: snapshot, state: state)
        }
        .alert("Undo Last Commit?", isPresented: $state.undoCommitRepository.isPresent()) {
            Button("Undo", role: .confirm) { state.undoLastCommit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will undo the last commit and return its changes to your working directory.")
        }
        .alert("Rename Commit", isPresented: $state.renameCommitRepository.isPresent()) {
            TextField("Commit message", text: $state.renameCommitMessage)
            Button("Rename") { state.renameLastCommit() }
            Button("Cancel", role: .cancel) { state.renameCommitMessage = "" }
        } message: {
            Text("Enter a new message for the latest commit.")
        }
        .alert("New Branch", isPresented: $state.newBranchRepository.isPresent()) {
            TextField("Branch name", text: $state.newBranchName)
            Button("Create") { state.createBranch() }
            Button("Cancel", role: .cancel) { state.newBranchName = "" }
        } message: {
            Text("Create a new branch from “\(state.newBranchRepository?.shownBranch ?? "HEAD")”")
        }
    }

    /// A folder's changes, its own each, so one's scroll position doesn't
    /// carry over to another.
    @ViewBuilder
    private func detail(_ folder: ProjectFolder?) -> some View {
        if let folder {
            Group {
                if let status = folder.status {
                    RepositoryChangesList(state: state, status: status)
                } else {
                    InitializeRepositoryView(project: state.project, folder: folder)
                }
            }
            .id(folder.key)
        } else {
            ContentUnavailableView("No Folders", systemImage: "folder")
        }
    }

    /// When to load what the scope shows of each repository: as the scope
    /// changes, and as the repositories do.
    private struct ReviewTrigger: Equatable {
        let scope: ChangesScope
        let repositories: [GitRepositoryStatus]
    }
}

/// The folders the Changes tab lists, the one whose changes show beside
/// the list selected. While they take turns none is, so a click on any
/// shows it.
private struct RepositoryList: View {
    let tab: ChangesTab
    let state: GitInspectorState
    let folders: [ProjectFolder]
    @Environment(\.isStageExpanded) private var isExpanded

    var body: some View {
        List(selection: Binding {
            isExpanded ? tab.shown(in: state)?.key : nil
        } set: { key in
            if let key { tab.show(key, in: state) }
        }) {
            ForEach(folders) { folder in
                RepositoryRow(state: state, folder: folder)
                    .tag(folder.key)
            }
        }
        .scrollContentBackground(.hidden)
    }
}

/// A folder in the Changes tab's list: its name, dimmed when there's
/// nothing to show, its branch and the commits it's ahead and behind, then
/// what its files add and remove under the scope.
private struct RepositoryRow: View {
    let state: GitInspectorState
    let folder: ProjectFolder

    var body: some View {
        let summary = folder.status.map(state.summary(of:))
        Label {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .foregroundStyle(summary?.hasChanges == true ? .primary : .secondary)
                        .lineLimit(1)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if summary?.isLoading == true {
                    ProgressView()
                        .controlSize(.small)
                } else if let lines = summary?.lines, !lines.isEmpty {
                    LineCounts(added: lines.added, removed: lines.removed)
                        .font(.callout)
                }
            }
        } icon: {
            Image(systemName: "folder")
        }
        .padding(.vertical, 2)
    }

    /// "main · ↑2 ↓1", or what the folder is when it's no repository.
    private var detail: String {
        guard let status = folder.status else { return "Not a Git Repository" }
        let ahead = status.unpushedCommits.count
        let behind = status.remoteAheadCount
        let sync = [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil].compactMap(\.self)
        return ([status.shownBranch] + (sync.isEmpty ? [] : [sync.joined(separator: " ")])).joined(separator: " · ")
    }
}

/// A folder that's no repository, offering to make it one.
private struct InitializeRepositoryView: View {
    let project: Project
    let folder: ProjectFolder
    @State private var showingFolderImporter = false

    var body: some View {
        ContentUnavailableView {
            Label("No Repository", systemImage: "arrow.triangle.branch")
        } description: {
            Text("This folder is not a Git repository.")
        } actions: {
            // Stacked, so both fit the inspector's narrowest width.
            VStack {
                Button("Initialize Repository") {
                    Task { await project.git.model.initializeRepository(in: folder.path) }
                }
                .buttonStyle(.borderedProminent)
                // Another folder could be the project's repository.
                if project.isLocal && project.scope.folders.count == 1 {
                    Button("Add Folders…") { showingFolderImporter = true }
                }
            }
            .controlSize(.small)
        }
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let folders = project.workspace?.folders else { return }
            project.send(.setFolders(folders + urls.map { $0.path(percentEncoded: false) }))
        }
    }
}

/// One repository's changes: its line, always on top, over a section for
/// each of its files under the scope. Every line under it is a section
/// header, so each takes over from the one pinned above it: a list pins
/// one level of headers.
private struct RepositoryChangesList: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    /// Whether the tab is wide enough for diffs side by side.
    @State private var fitsSideBySide = false
    @AppStorage(DiffLayout.key) private var preferredLayout = DiffLayout.standard

    var body: some View {
        VStack(spacing: 0) {
            // In line with the files' headers in the list below, which sit
            // that far in from the list's own 7pt row inset.
            RepositoryChangesHeader(state: state, status: status)
                .padding(.horizontal, 7 + CGFloat.stackRowInset)
                .padding(.vertical, 6)
            Divider()
            List {
                // Another repository's branch or commit shows only there.
                if state.scope.shows(status) {
                    RepositoryChanges(state: state, status: status, layout: preferredLayout.fitting(sideBySide: fitsSideBySide))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        // Just whether it fits, so resizing doesn't redraw every section.
        .onGeometryChange(for: Bool.self) { $0.size.width >= DiffLayout.sideBySideWidth } action: { fitsSideBySide = $0 }
    }
}

/// What a repository's line and row say of it under the Changes tab's scope.
struct RepositoryChangesSummary {
    /// What the files shown add and remove in all, when that's known.
    var lines: GitLineCounts?
    var isLoading = false
    /// Whether there's anything to show; unpushed commits stand in for
    /// uncommitted changes when there are none.
    var hasChanges: Bool
}

extension GitInspectorState {
    /// What a repository has under the scope: its uncommitted changes, or
    /// what's loaded of it, while the scope shows it.
    func summary(of status: GitRepositoryStatus) -> RepositoryChangesSummary {
        guard scope.shows(status), let target = scope.target(for: status) else {
            return RepositoryChangesSummary(lines: status.uncommittedLines, hasChanges: status.isDirty || !status.unpushedCommits.isEmpty)
        }
        let review = reviews[target]
        return RepositoryChangesSummary(
            lines: review?.comparison.map { GitLineCounts(added: $0.added, removed: $0.removed) },
            isLoading: review?.isLoading ?? true,
            hasChanges: review?.stage == nil || !(review?.files.isEmpty ?? true)
        )
    }
}

/// A repository's files under the scope, below its line.
private struct RepositoryChanges: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    let layout: DiffLayout

    private var root: URL { status.repositoryRootURL }
    private var diffs: FileDiffStackModel { state.diffs }

    var body: some View {
        if let target = state.scope.target(for: status) {
            if let review = state.reviews[target] {
                if let loadError = review.loadError {
                    Text(loadError)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, .stackRowInset)
                        .padding(.vertical, 8)
                        .stackRow()
                } else if let stage = review.stage {
                    FileDiffSections(
                        project: state.project,
                        files: review.files.map { FileDiffItem($0.file, in: review.target.repository, stage: stage, added: $0.added, removed: $0.removed) },
                        status: nil,
                        model: diffs,
                        layout: layout
                    )
                }
            }
        } else if !status.isDirty && !status.unpushedCommits.isEmpty {
            unpushedCommits
        } else {
            uncommittedFiles
        }
    }

    /// The staged files, then the rest, each set under its name when both have files.
    @ViewBuilder
    private var uncommittedFiles: some View {
        let staged = status.stagedFiles.map { FileDiffItem($0, in: root, stage: .staged) }
        let unstaged = status.unstagedFiles.map { FileDiffItem($0, in: root, stage: .unstaged) }
        if !staged.isEmpty && !unstaged.isEmpty {
            caption("Staged")
            FileDiffSections(project: state.project, files: staged, status: status, model: diffs, layout: layout)
            caption("Unstaged")
            FileDiffSections(project: state.project, files: unstaged, status: status, model: diffs, layout: layout)
        } else {
            FileDiffSections(project: state.project, files: staged + unstaged, status: status, model: diffs, layout: layout)
        }
    }

    /// The unpushed commits, in place of the uncommitted changes while
    /// there are none: each opening its own changes, or all reviewed together.
    @ViewBuilder
    private var unpushedCommits: some View {
        let commits = status.unpushedCommits
        // The rest are in the repository's history.
        let limit = 20
        Section {
            ForEach(commits.prefix(limit)) { commit in
                CommitRow(commit: commit) { state.show(.commit(commit.hash, message: commit.message, in: root)) }
            }
            if commits.count > limit {
                Button("\(commits.count - limit) More…") { state.commitLogRepository = status }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.horizontal, .stackRowInset)
                    .padding(.vertical, 4)
                    .stackRow()
            }
        } header: {
            captionLabel(status.hasTrackingBranch ? "Unpushed Commits" : "Commits Not on a Remote") {
                Button("Review") { state.reviewUnpushed(status) }
                    .controlSize(.small)
                    .help("Show these commits’ changes together")
            }
        }
    }

    /// A header, so it takes over from the file pinned above it.
    private func caption(_ title: String) -> some View {
        Section {
            EmptyView()
        } header: {
            captionLabel(title) { EmptyView() }
        }
    }

    private func captionLabel(_ title: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
        .padding(.horizontal, .stackRowInset)
        .padding(.vertical, 4)
        .stackRow()
    }
}

/// An unpushed commit, showing its changes on click.
private struct CommitRow: View {
    let commit: GitUnpushedCommit
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(commit.hash.prefix(7))
                    .monospaced()
                    .foregroundStyle(.secondary)
                Text(commit.message)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, .stackRowInset)
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(commit.message)
        .stackRow()
    }
}

/// What an operation just did, at the foot of the tab until it's dismissed
/// or a few seconds pass.
private struct SuccessBanner: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .lineLimit(3)
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .font(.caption)
        .padding(8)
        .padding(.horizontal, 2)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .task(id: message) {
            try? await Task.sleep(for: .seconds(3))
            dismiss()
        }
    }
}
