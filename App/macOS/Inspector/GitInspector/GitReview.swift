import Foundation
import Observation

/// Changes the Git tab lists in place of the working changes: one commit's,
/// a branch's since it left its base, as a pull request would show them, or
/// a pull request's own branch against the branch it merges into.
@MainActor
@Observable
final class GitReview {
    /// What's reviewed, and in which repository's checkout.
    struct Target: Hashable {
        enum Subject: Hashable {
            /// `head` is a branch, or nil for the checkout itself with its
            /// uncommitted changes.
            case branch(head: String?)
            /// One of a task's pull requests, read as it changes.
            case pullRequest(taskID: String, url: URL)
            case commit(hash: String, message: String)
        }

        var subject: Subject
        var repository: URL
    }

    unowned let project: Project
    let target: Target
    /// A checkout the Git tab shows, on its branch.
    struct Checkout: Equatable {
        var repository: URL
        var branch: String?

        init(_ status: GitRepositoryStatus) {
            repository = status.repositoryRootURL
            branch = status.branchName
        }
    }

    /// The checkout the Git tab showed when the review began: once the tab
    /// shows another, the checkout's own review moves to it and any other
    /// ends. A pull request's is its own, which the tab moves to; nil until
    /// its status arrives.
    var shown: Checkout?
    private(set) var files: [GitComparedFile] = []
    /// What the files' diffs are taken between, once they've loaded.
    private(set) var stage: GitDiffStage?
    private(set) var comparison: GitComparison?
    private(set) var isLoading = false
    private(set) var loadError: String?
    var selectedFileID: GitComparedFile.ID?

    init(_ target: Target, in project: Project, shown: GitRepositoryStatus?) {
        self.target = target
        self.project = project
        self.shown = shown.map(Checkout.init)
    }

    /// The pull request as its task has it now; nil once it's unlinked.
    var pullRequest: PullRequest? {
        guard case .pullRequest(let taskID, let url) = target.subject else { return nil }
        return project.host.task(taskID)?.pullRequests.first { $0.url == url }
    }

    /// Loads the files; a pull request's are fetched first, always when
    /// `fetching`, else unless they were a few minutes ago.
    func load(fetching: Bool = false) async {
        loadError = nil
        isLoading = true
        defer { isLoading = false }
        let shownStage = stage
        let root = target.repository
        do {
            switch target.subject {
            case .commit(let hash, _):
                guard case .files(let commitFiles) = try await project.git(.commitFiles(hash: hash), in: root) else {
                    throw HostClientError.unexpectedReply
                }
                files = commitFiles.map { GitComparedFile(file: $0, added: nil, removed: nil) }
                stage = .commit(hash: hash)
            case .branch(let head):
                // Asked on every load: the checkout may have switched branch.
                try await compare(base: project.git.base(of: target), head: head)
            case .pullRequest:
                guard let pullRequest, let remote = pullRequest.local?.remote else { throw UnlinkedPullRequest() }
                // Offline, the remote's branches as last fetched.
                _ = try? await project.git(fetching ? .fetch : .fetchIfStale, in: root)
                guard case .branches(let listing) = try await project.git(.branches, in: root) else {
                    throw HostClientError.unexpectedReply
                }
                // What GitHub shows: its copies of both branches, however far
                // the local ones are behind; the local branch only once the
                // remote one is gone, as after merging.
                let base = pullRequest.base.map { "\(remote)/\($0)" }
                let remoteHead = "\(remote)/\(pullRequest.branch)"
                let head = listing.remoteBranches.contains { $0.name == remoteHead } ? remoteHead : pullRequest.branch
                try await compare(base: base, head: head)
            }
            keepShownDiff(comparedBefore: shownStage)
        } catch {
            files = []
            selectedFileID = nil
            loadError = error.localizedDescription
        }
    }

    private func compare(base: String?, head: String?) async throws {
        guard case .comparison(let compared) = try await project.git(.compare(base: base, head: head), in: target.repository) else {
            throw HostClientError.unexpectedReply
        }
        comparison = compared
        files = compared.files
        stage = .comparison(mergeBase: compared.mergeBase, head: head)
    }

    /// Opens a file's diff in the editor.
    func openDiff(of id: GitComparedFile.ID) {
        guard let stage, let file = files.first(where: { $0.id == id })?.file else { return }
        project.editor.openDiff(file.fileURL, in: target.repository, stage: stage, kind: file.kind)
    }

    /// A refresh keeps the selected file, and opens its diff again when the
    /// base it's taken from moved, or else reads it again where it shows.
    private func keepShownDiff(comparedBefore shownStage: GitDiffStage?) {
        guard let id = selectedFileID, let file = files.first(where: { $0.id == id })?.file else {
            selectedFileID = nil
            return
        }
        if stage != shownStage {
            openDiff(of: id)
        } else if let stage {
            project.editor.reloadDiff(file.fileURL, in: target.repository, stage: stage, kind: file.kind)
        }
    }
}

private struct UnlinkedPullRequest: LocalizedError {
    var errorDescription: String? { "This pull request is no longer linked to its chat, or its repository isn’t on this Mac." }
}
