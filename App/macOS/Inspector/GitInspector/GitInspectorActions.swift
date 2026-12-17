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
    /// The repository a new branch is named for while the alert shows.
    var newBranchRepository: GitRepositoryStatus?
    var newBranchName = ""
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

    // MARK: - Scope

    /// Shows `scope` in the tab, loading each repository's changes and diffs afresh.
    func show(_ scope: ChangesScope) {
        guard scope != self.scope else { return }
        self.scope = scope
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
            loadedAt = loadedAt.filter { targets.contains($0.key) }
        }
        for (status, target) in shown {
            let basis = target.readsWorkingTree ? status : nil
            if reviews[target] != nil, let loaded = loadedAt[target], loaded == basis { continue }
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

    /// Refreshes every repository listed, then loads its changes and diffs again.
    func refresh() async {
        let repositories = listedRepositories
        for status in repositories {
            await model.refresh(status)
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
        chosenBases[review.target] = base
        await review.load()
    }

    func base(of target: GitReview.Target) -> String? { chosenBases[target] }

    /// Lists a checkout's branches, unless they're listed already and not `reloading`.
    func loadBranches(at checkout: URL, reloading: Bool = false) async {
        guard reloading || branchListings[checkout] == nil,
              case .branches(let listing) = try? await project.git(.branches, in: checkout) else { return }
        branchListings[checkout] = listing
    }

    // MARK: - Repository actions

    func createBranch() {
        guard let repository = newBranchRepository else { return }
        let name = newBranchName
        Task { await model.createBranch(named: name, in: repository) }
    }
}
