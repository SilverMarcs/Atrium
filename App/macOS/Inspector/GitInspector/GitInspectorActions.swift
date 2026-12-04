import Foundation
import Observation

/// The Git inspector of one project: its source control, and the inspector's
/// own alerts and sheets in flight, with the actions behind them.
@MainActor
@Observable
final class GitInspectorState {
    unowned let project: Project
    let model: SourceControl
    var selectedFileID: String?
    var commitMessage = ""
    var showNewBranchSheet = false
    var newBranchName = ""
    var unpushedExpanded = true
    var stagedExpanded = true
    var unstagedExpanded = true
    var showRenameCommitAlert = false
    var renameCommitMessage = ""
    var showUndoLastCommitAlert = false
    var showCommitLogSheet = false
    /// The repository the branch sheet manages while it's shown. Kept as it
    /// was opened, so the sheet stays put while the status reloads under it.
    var branchListSnapshot: GitRepositoryStatus?
    /// What the tab lists in place of the working changes, if anything.
    var review: GitReview?
    /// The branches of a repository, kept to name and switch what a branch
    /// review of it is compared with.
    private var branchListing: (repository: URL, listing: GitBranchListing)?
    /// The bases branch reviews were switched to, by repository and branch
    /// name. Kept only while the app runs.
    private var chosenBases: [GitReview.Target: String] = [:]

    init(project: Project) {
        self.project = project
        model = SourceControl(host: project.host, workspaceID: project.workspaceID)
    }

    var currentSnapshot: GitRepositoryStatus? { model.status }

    /// Handles state-only actions. View-specific actions (`.commit`, `.showInFileTree`)
    /// are no-ops here and must be dispatched by the calling view.
    func perform(_ action: GitAction) {
        switch action {
        case .stage(let files, let snapshot):
            Task { await model.stage(files, in: snapshot) }
        case .unstage(let files, let snapshot):
            Task { await model.unstage(files, in: snapshot) }
        case .stageAll(let snapshot):
            Task { await model.stage(snapshot.unstagedFiles, in: snapshot) }
        case .unstageAll(let snapshot):
            Task { await model.unstage(snapshot.stagedFiles, in: snapshot) }
        case .discard(let files, let snapshot):
            model.prompt = .discard(files, snapshot)
        case .discardAll(let snapshot):
            model.prompt = .discard(nil, snapshot)
        case .push(let snapshot):
            Task { await model.push(snapshot) }
        case .commit, .showInFileTree:
            break
        }
    }

    /// Points a repository at one of its worktrees (or back at the main one).
    /// Changing the project's checkouts follows a new Git scope, so no refresh.
    func activateWorktree(_ worktree: GitWorktreeInfo, in snapshot: GitRepositoryStatus) {
        project.scope.showWorktree(worktree.isMain ? nil : worktree.path, of: snapshot.mainRepositoryURL)
    }

    func undoLastCommit() {
        guard let snapshot = currentSnapshot else { return }
        Task { await model.undoLastCommit(snapshot) }
    }

    func renameLastCommit() {
        guard let snapshot = currentSnapshot else { return }
        let message = renameCommitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        Task {
            await model.amendCommitMessage(message, in: snapshot)
            renameCommitMessage = ""
        }
    }

    /// Lists a review's changes in place of the working changes, keeping the
    /// one already shown. A pull request's checkout is its own, so its review
    /// starts before the tab shows a repository, or while it shows another,
    /// and moves the project's pages to it.
    func showReview(_ target: GitReview.Target) {
        guard review?.target != target else { return }
        let review = GitReview(target, in: project, shown: nil)
        if case .pullRequest = target.subject {
            showCheckout(of: review)
        } else if currentSnapshot == nil {
            return
        }
        // A pull request's checkout shows now, or once its status arrives.
        review.shown = currentSnapshot.map(GitReview.Checkout.init)
        self.review = review
    }

    /// Shows a pull request's repository, through the checkout of its branch
    /// when it has one, so the footer names what the tab lists.
    private func showCheckout(of review: GitReview) {
        guard let pullRequest = review.pullRequest,
              let status = project.scope.repositories?.first(where: { $0.mainRepositoryURL == review.target.repository }) else { return }
        if !project.scope.isLocked(status),
           let worktree = status.worktrees.first(where: { !$0.isBare && $0.branch == pullRequest.branch }) {
            activateWorktree(worktree, in: status)
        } else {
            project.scope.selectedFolder = status.mainRepositoryURL
        }
    }

    /// Keeps the review with the checkout the tab shows, as the footer or the
    /// task followed changes it: the checkout's own review moves to the new
    /// one, and any other ends.
    func follow() {
        guard let review, let snapshot = currentSnapshot else { return }
        let checkout = GitReview.Checkout(snapshot)
        guard let shown = review.shown else {
            review.shown = checkout
            return
        }
        guard shown != checkout else { return }
        if case .branch(nil) = review.target.subject, review.target.repository == shown.repository {
            self.review = GitReview(
                GitReview.Target(subject: .branch(head: nil), repository: snapshot.repositoryRootURL),
                in: project,
                shown: snapshot
            )
        } else {
            self.review = nil
        }
    }

    /// Compares a branch review with `base`, and keeps comparing that branch
    /// with it while the app runs.
    func compare(_ review: GitReview, with base: String) async {
        if let branch = namedBranch(of: review.target) { chosenBases[branch] = base }
        await review.load()
    }

    /// A branch's base as last chosen, else that of this repository's pull
    /// request it's the head of; nil leaves the host to tell the branch it
    /// most likely left.
    func base(of target: GitReview.Target) -> String? {
        guard let branch = namedBranch(of: target), case .branch(let name?) = branch.subject else { return nil }
        if let chosen = chosenBases[branch] { return chosen }
        guard let snapshot = currentSnapshot,
              let pullRequest = project.host.tasks?.tasks.lazy.flatMap(\.pullRequests).first(where: {
                  $0.branch == name && $0.base != nil && $0.local?.repository == snapshot.mainRepositoryURL
              }),
              let base = pullRequest.base, let remote = pullRequest.local?.remote else { return nil }
        return snapshot.localBranches.contains(base) ? base : "\(remote)/\(base)"
    }

    /// A branch target with the checkout's branch named, so a choice stays
    /// with the branch rather than the checkout; nil when it has no name.
    private func namedBranch(of target: GitReview.Target) -> GitReview.Target? {
        guard case .branch(let head) = target.subject else { return nil }
        let name = head ?? (target.repository == currentSnapshot?.repositoryRootURL ? currentSnapshot?.branchName : nil)
        return name.map { GitReview.Target(subject: .branch(head: $0), repository: target.repository) }
    }

    /// The shown repository's branches, once listed.
    var branches: GitBranchListing? {
        branchListing.flatMap { $0.repository == currentSnapshot?.repositoryRootURL ? $0.listing : nil }
    }

    /// Lists the shown repository's branches, unless they're listed already
    /// and not `reloading`.
    func loadBranches(reloading: Bool = false) async {
        guard let root = currentSnapshot?.repositoryRootURL, reloading || branches == nil,
              case .branches(let listing) = try? await project.git(.branches, in: root) else { return }
        branchListing = (root, listing)
    }

    func fetch() {
        guard let snapshot = currentSnapshot else { return }
        Task { await model.fetch(snapshot) }
    }

    func createBranch(named name: String) {
        guard let snapshot = currentSnapshot else { return }
        Task { await model.createBranch(named: name, in: snapshot) }
    }
}
