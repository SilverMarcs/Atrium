import Foundation
import Observation

/// The Changes tab of one project: its source control, what the tab shows
/// of every repository, and the alerts and sheets in flight, with the
/// actions behind them.
@MainActor
@Observable
final class GitInspectorState {
    unowned let project: Project
    let model: SourceControl
    /// What the tab shows of every repository.
    private(set) var scope = ChangesScope.uncommitted
    /// Each repository's changes under the scope, once they're asked for.
    private(set) var reviews: [GitReview.Target: GitReview] = [:]
    /// The diffs the tab shows under the scope, and their folds.
    let diffs = FileDiffStackModel()
    /// The status each review was last loaded at, for those compared with
    /// the working tree; nil for the others.
    @ObservationIgnored private var loadedAt: [GitReview.Target: GitRepositoryStatus?] = [:]
    /// Each repository's draft commit message, by checkout.
    var commitMessages: [URL: String] = [:]
    /// The repository a new branch is named for while the alert shows.
    var newBranchRepository: GitRepositoryStatus?
    var newBranchName = ""
    /// The repository whose latest commit is renamed while the alert shows.
    var renameCommitRepository: GitRepositoryStatus?
    var renameCommitMessage = ""
    /// The repository whose latest commit is undone once confirmed.
    var undoCommitRepository: GitRepositoryStatus?
    /// The repository whose history the sheet shows.
    var commitLogRepository: GitRepositoryStatus?
    /// The repository the branch sheet manages while it's shown. Kept as it
    /// was opened, so the sheet stays put while the status reloads under it.
    var branchListSnapshot: GitRepositoryStatus?
    /// Each checkout's branches, kept to name and switch what a branch
    /// review of it is compared with.
    private(set) var branchListings: [URL: GitBranchListing] = [:]
    /// The bases branch reviews were switched to, by repository and branch
    /// name. Kept only while the app runs.
    private var chosenBases: [GitReview.Target: String] = [:]
    /// The branch whose unpushed commits the scope shows, compared with the
    /// remote branch it tracks until the scope changes or another base is chosen.
    private var unpushedReview: GitReview.Target?

    init(project: Project) {
        self.project = project
        model = SourceControl(host: project.host, workspaceID: project.workspaceID)
    }

    /// The folders the tab lists: those the chat's task touched, or all of
    /// them when it touched none, and the repository the scope is one of,
    /// which may be one the task didn't touch.
    var listedFolders: [ProjectFolder] {
        let folders = project.scope.taskFolders
        guard let checkout = scope.repository, !folders.contains(where: { $0.status?.contains(checkout) == true }),
              let scoped = project.scope.folders.first(where: { $0.status?.contains(checkout) == true }) else { return folders }
        return folders + [scoped]
    }

    /// Whether the tab lists its folders, rather than showing its one folder's changes alone.
    var listsFolders: Bool { listedFolders.count > 1 }

    /// The repositories among the folders listed.
    var listedRepositories: [GitRepositoryStatus] { listedFolders.compactMap(\.status) }

    /// The repository at a checkout, as its status has it now.
    func status(at checkout: URL) -> GitRepositoryStatus? {
        model.repositories?.first { $0.repositoryRootURL == checkout }
    }

    // MARK: - Scope

    /// Shows `scope` in the tab, loading each repository's changes and diffs afresh.
    func show(_ scope: ChangesScope) {
        guard scope != self.scope else { return }
        self.scope = scope
        unpushedReview = nil
        reviews = [:]
        loadedAt = [:]
        diffs.removeDiffs()
    }

    /// Loads what the scope shows of each repository it shows, unless it's
    /// loaded already: again for one compared with its working tree once
    /// its status changes.
    func loadReviews() async {
        let shown = listedRepositories.filter(scope.shows).compactMap { status in
            scope.target(for: status).map { (status, $0) }
        }
        // A checkout switched to another worktree is another target.
        let targets = Set(shown.map(\.1))
        if reviews.keys.contains(where: { !targets.contains($0) }) {
            reviews = reviews.filter { targets.contains($0.key) }
        }
        for (status, target) in shown {
            let basis = target.readsWorkingTree ? status : nil
            if let loaded = loadedAt[target], loaded == basis { continue }
            let review = reviews[target] ?? GitReview(target, in: project)
            reviews[target] = review
            await review.load()
            if Task.isCancelled, review.loadError != nil { return }
            // Kept even when this task is cancelled meanwhile: the review loaded.
            loadedAt[target] = basis
            guard !Task.isCancelled else { return }
            if case .branch = target.subject { await loadBranches(at: target.repository) }
        }
    }

    /// Fetches every repository listed, then loads its changes and diffs again.
    func refresh() async {
        let repositories = listedRepositories
        for status in repositories {
            await model.fetch(status)
        }
        for status in repositories {
            diffs.reload(status.repositoryRootURL)
        }
        for review in reviews.values {
            await review.load()
            await loadBranches(at: review.target.repository, reloading: true)
        }
    }

    /// Compares a branch review with `base`, and keeps comparing that branch
    /// with it while the app runs.
    func compare(_ review: GitReview, with base: String) async {
        if let branch = namedBranch(of: review.target) {
            chosenBases[branch] = base
            if branch == unpushedReview { unpushedReview = nil }
        }
        await review.load()
    }

    /// Shows the commits a repository hasn't pushed together: its branch
    /// against the remote branch it tracks, or against its base when it
    /// tracks none.
    func reviewUnpushed(_ status: GitRepositoryStatus) {
        show(.branches)
        unpushedReview = namedBranch(of: GitReview.Target(subject: .branch(head: nil), repository: status.repositoryRootURL))
    }

    /// A branch's base: the remote branch it tracks while its unpushed
    /// commits are reviewed, else as last chosen, else that of this
    /// repository's pull request it's the head of; nil leaves the host to
    /// tell the branch it most likely left.
    func base(of target: GitReview.Target) -> String? {
        guard let branch = namedBranch(of: target), case .branch(let name?) = branch.subject else { return nil }
        let status = model.repositories?.first(where: { $0.contains(target.repository) })
        if branch == unpushedReview, let upstream = status?.upstreamBranch { return upstream }
        if let chosen = chosenBases[branch] { return chosen }
        guard let status,
              let pullRequest = project.host.tasks?.tasks.lazy.flatMap(\.pullRequests).first(where: {
                  $0.branch == name && $0.base != nil && $0.local?.repository == status.mainRepositoryURL
              }),
              let base = pullRequest.base, let remote = pullRequest.local?.remote else { return nil }
        return status.localBranches.contains(base) ? base : "\(remote)/\(base)"
    }

    /// A branch target with the checkout's branch named, so a choice stays
    /// with the branch rather than the checkout; nil when it has no name.
    private func namedBranch(of target: GitReview.Target) -> GitReview.Target? {
        guard case .branch(let head) = target.subject else { return nil }
        let name = head ?? status(at: target.repository)?.branchName
        return name.map { GitReview.Target(subject: .branch(head: $0), repository: target.repository) }
    }

    /// Lists a checkout's branches, unless they're listed already and not `reloading`.
    func loadBranches(at checkout: URL, reloading: Bool = false) async {
        guard reloading || branchListings[checkout] == nil,
              case .branches(let listing) = try? await project.git(.branches, in: checkout) else { return }
        branchListings[checkout] = listing
    }

    // MARK: - Repository actions

    /// Commits a repository's staged files, or every change when none are
    /// staged. Whether it committed.
    func commit(message: String, in status: GitRepositoryStatus) async -> Bool {
        var status = status
        if status.stagedFiles.isEmpty {
            await model.stage(status.unstagedFiles, in: status)
            guard let staged = self.status(at: status.repositoryRootURL) else { return false }
            status = staged
        }
        return await model.commit(message: message, in: status)
    }

    /// Points a repository at one of its worktrees (or back at the main one).
    /// Changing the project's checkouts follows a new Git scope, so no refresh.
    func activateWorktree(_ worktree: GitWorktreeInfo, in snapshot: GitRepositoryStatus) {
        project.scope.showWorktree(worktree.isMain ? nil : worktree.path, of: snapshot.mainRepositoryURL)
    }

    func undoLastCommit() {
        guard let repository = undoCommitRepository else { return }
        let status = status(at: repository.repositoryRootURL) ?? repository
        Task { await model.undoLastCommit(status) }
    }

    func renameLastCommit() {
        guard let repository = renameCommitRepository else { return }
        let message = renameCommitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        let status = status(at: repository.repositoryRootURL) ?? repository
        Task {
            await model.amendCommitMessage(message, in: status)
            renameCommitMessage = ""
        }
    }

    func createBranch() {
        guard let repository = newBranchRepository else { return }
        let name = newBranchName
        Task { await model.createBranch(named: name, in: repository) }
    }
}
