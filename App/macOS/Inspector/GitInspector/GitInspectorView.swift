import SwiftUI
import UniformTypeIdentifiers

struct GitInspectorView: View {
    @Bindable var state: GitInspectorState
    @Environment(AppModel.self) private var app

    private var snapshot: GitRepositoryStatus? { state.currentSnapshot }

    @State private var showingFolderImporter = false

    /// Whether the folder shown is a repository.
    private var hasRepository: Bool { snapshot != nil }

    var body: some View {
        // Sheets and alerts hang off this stable container: the status goes
        // briefly missing while another checkout's loads, and removing the
        // view presenting a sheet or alert mid-presentation crashes AppKit.
        Group {
            if hasRepository || state.review != nil {
                repositoryView
            } else if state.model.repositories == nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                initializeView
            }
        }
        .sheet(isPresented: $state.showCommitLogSheet) {
            GitCommitLogSheet(state: state)
        }
        .sheet(isPresented: Binding(
            get: { state.branchListSnapshot != nil },
            set: { if !$0 { state.branchListSnapshot = nil } }
        )) {
            if let snapshot = state.branchListSnapshot {
                GitBranchListSheet(snapshot: snapshot, state: state)
            }
        }
        .alert("Undo Last Commit?", isPresented: $state.showUndoLastCommitAlert) {
            Button("Undo", role: .confirm) {
                state.undoLastCommit()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will undo the last commit and return its changes to your working directory.")
        }
        .alert("Rename Commit", isPresented: $state.showRenameCommitAlert) {
            TextField("Commit message", text: $state.renameCommitMessage)
            Button("Rename") {
                state.renameLastCommit()
            }
            Button("Cancel", role: .cancel) { state.renameCommitMessage = "" }
        } message: {
            Text("Enter a new message for the latest commit.")
        }
        .alert("New Branch", isPresented: $state.showNewBranchSheet) {
            TextField("Branch name", text: $state.newBranchName)
            Button("Create") {
                state.createBranch(named: state.newBranchName)
            }
            Button("Cancel", role: .cancel) { state.newBranchName = "" }
        } message: {
            Text("Create a new branch from \"\(snapshot?.branchName ?? "HEAD")\"")
        }
    }

    private var initializeView: some View {
        ContentUnavailableView {
            Label("No Repository", systemImage: "arrow.triangle.branch")
        } description: {
            Text("This folder is not a Git repository.")
        } actions: {
            // Stacked, so both fit the inspector's narrowest width.
            VStack {
                Button("Initialize Repository") {
                    Task { await state.model.initializeRepository() }
                }
                .buttonStyle(.borderedProminent)
                if state.project.isLocal {
                    Button("Add Folders…") { showingFolderImporter = true }
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .bottom) {
            InspectorScopeFooter(project: state.project)
        }
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let folders = state.project.workspace?.folders else { return }
            state.project.send(.setFolders(folders + urls.map { $0.path(percentEncoded: false) }))
        }
    }

    private var repositoryView: some View {
        Group {
            if let review = state.review {
                GitReviewList(review: review)
            } else {
                GitInspectorChangesList(state: state)
            }
        }
        .safeAreaBar(edge: .top) {
            // Placed as the other tabs place their search fields.
            VStack(spacing: 8) {
                GitScopeMenu(state: state)
                if state.review == nil {
                    GitInspectorCommitArea(state: state)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 9)
        }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: 0) {
                if let banner = activeBanner {
                    bannerView(banner)
                        .transition(.move(edge: .bottom))
                        .padding([.horizontal, .top])
                }
                InspectorScopeFooter(project: state.project)
            }
            .animation(.easeInOut(duration: 0.2), value: activeBanner)
        }
        .task(id: snapshot?.branchName) {
            guard let snapshot, snapshot.branchName != nil else { return }
            await state.model.fetchIfStale(snapshot)
        }
        .task(id: snapshot?.repositoryRootURL) {
            await state.loadBranches()
        }
        .onChange(of: reviewIsStale, initial: true) { _, isStale in
            if isStale { state.review = nil }
        }
    }

    /// A review ends once the tab shows another repository than the one it
    /// began on, or once its pull request is no longer the open chat's, or
    /// no longer checked out here.
    private var reviewIsStale: Bool {
        guard let review = state.review else { return false }
        if let shown = review.shownRepository, let snapshot, shown != snapshot.repositoryRootURL { return true }
        guard case .pullRequest(let taskID, _) = review.target.subject else { return false }
        return taskID != app.selectedTask?.task.id || review.pullRequest?.local == nil
    }

    // MARK: - Banner

    private enum BannerKind: Equatable {
        case success(String)
    }

    private var activeBanner: BannerKind? {
        if let success = state.model.successMessage { return .success(success) }
        return nil
    }

    @ViewBuilder
    private func bannerView(_ banner: BannerKind) -> some View {
        let message: String = switch banner {
        case .success(let msg): msg
        }
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .lineLimit(3)
            Spacer()
            Button {
                dismissBanner(banner)
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .font(.caption)
        .padding(8)
        .padding(.horizontal, 2)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .task(id: banner) {
            try? await Task.sleep(for: .seconds(3))
            dismissBanner(banner)
        }
    }

    private func dismissBanner(_ banner: BannerKind) {
        switch banner {
        case .success(let msg):
            if state.model.successMessage == msg { state.model.successMessage = nil }
        }
    }
}
