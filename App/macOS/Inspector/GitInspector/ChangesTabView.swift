import SwiftUI
import UniformTypeIdentifiers

/// The Changes tab: one scrolling review of the project's repositories (the
/// task's when it touched some), each under a line with its branch and actions, its changed
/// files' diffs stacked below, as the scope menu at the top picks.
struct ChangesTabView: View {
    @Bindable var state: GitInspectorState
    /// Whether the tab is wide enough for diffs side by side.
    @State private var fitsSideBySide = false
    @State private var showingFolderImporter = false
    @AppStorage(DiffLayout.key) private var preferredLayout = DiffLayout.standard

    private var project: Project { state.project }
    private var diffs: FileDiffStackModel { state.diffs }

    var body: some View {
        // Sheets and alerts hang off this stable container: removing the
        // view presenting one mid-presentation crashes AppKit.
        Group {
            let folders = project.scope.folders
            if state.model.repositories == nil {
                ProgressView()
            } else if folders.count == 1, let folder = folders.first, folder.status == nil {
                initializeView(folder)
            } else {
                review
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var review: some View {
        let layout = preferredLayout.fitting(sideBySide: fitsSideBySide)
        // Every line a section header, so each takes over from the one
        // pinned above it: a list pins one level of headers, so a
        // repository's line heads an empty section over its files' sections.
        return List {
            ForEach(state.listedFolders) { folder in
                if let status = folder.status {
                    if state.scope.shows(status) {
                        RepositoryChanges(state: state, status: status, diffs: diffs, layout: layout)
                    }
                } else if state.scope.repository == nil {
                    Section {
                        EmptyView()
                    } header: {
                        HStack(spacing: 8) {
                            Label("\(folder.name) · Not a Git Repository", systemImage: "folder")
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button("Initialize") {
                                Task { await state.model.initializeRepository(in: folder.path) }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .help("Initialize Repository")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Just whether it fits, so resizing doesn't redraw every section.
        .onGeometryChange(for: Bool.self) { $0.size.width >= DiffLayout.sideBySideWidth } action: { fitsSideBySide = $0 }
        // Here rather than on each repository's line, which the stack drops
        // once it scrolls away.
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
    }

    /// The project's one folder, not a repository.
    private func initializeView(_ folder: ProjectFolder) -> some View {
        ContentUnavailableView {
            Label("No Repository", systemImage: "arrow.triangle.branch")
        } description: {
            Text("This folder is not a Git repository.")
        } actions: {
            // Stacked, so both fit the inspector's narrowest width.
            VStack {
                Button("Initialize Repository") {
                    Task { await state.model.initializeRepository(in: folder.path) }
                }
                .buttonStyle(.borderedProminent)
                if project.isLocal {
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

    /// When to load what the scope shows of each repository: as the scope
    /// changes, and as the repositories do.
    private struct ReviewTrigger: Equatable {
        let scope: ChangesScope
        let repositories: [GitRepositoryStatus]
    }
}

/// A repository in the Changes tab: its line, heading an empty section,
/// then a section for each of its files under the scope.
private struct RepositoryChanges: View {
    let state: GitInspectorState
    let status: GitRepositoryStatus
    let diffs: FileDiffStackModel
    let layout: DiffLayout

    private var root: URL { status.repositoryRootURL }

    var body: some View {
        let target = state.scope.target(for: status)
        let review = target.flatMap { state.reviews[$0] }
        Section {
            EmptyView()
        } header: {
            header(review: review, isReviewed: target != nil)
        }
        if !diffs.isCollapsed(repository: root) {
            files(review: review, isReviewed: target != nil)
        }
    }

    @ViewBuilder
    private func files(review: GitReview?, isReviewed: Bool) -> some View {
        if !isReviewed {
            if !status.isDirty && !status.unpushedCommits.isEmpty {
                unpushedCommits
            } else {
                uncommittedFiles
            }
        } else if let review {
            if let loadError = review.loadError {
                Text(loadError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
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
    }

    private func header(review: GitReview?, isReviewed: Bool) -> some View {
        let lines: GitLineCounts?
        let hasChanges: Bool
        if isReviewed {
            lines = review?.comparison.map { GitLineCounts(added: $0.added, removed: $0.removed) }
            hasChanges = review?.stage == nil || !(review?.files.isEmpty ?? true)
        } else {
            lines = status.uncommittedLines
            // Unpushed commits stand in for changes when there are none.
            hasChanges = status.isDirty || !status.unpushedCommits.isEmpty
        }
        return RepositoryChangesHeader(
            state: state,
            status: status,
            lines: lines,
            isLoading: review?.isLoading ?? isReviewed,
            hasChanges: hasChanges,
            isCollapsed: Binding { diffs.isCollapsed(repository: root) } set: { _ in diffs.toggleCollapsed(repository: root) }
        )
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
                    .padding(.horizontal, 12)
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
        .padding(.horizontal, 12)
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
            .padding(.horizontal, 12)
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
