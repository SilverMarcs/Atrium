import Foundation
import Observation

enum ChangesScope: Hashable {
    /// Every checkout’s working tree.
    case uncommitted
    /// Every repository's checkout, with its uncommitted changes, against
    /// the base its branch left.
    case branches
    case commit(_ hash: String, message: String, in: URL)

    /// The one repository shown, or nil for all of them.
    var repository: URL? {
        if case .commit(_, _, let root) = self { root } else { nil }
    }

    /// Whether a repository shows under this scope.
    func shows(_ status: GitRepositoryStatus) -> Bool {
        repository.map(status.contains) ?? true
    }

    /// What's loaded of a repository it shows; nil for its uncommitted
    /// changes, which its status lists.
    func target(for status: GitRepositoryStatus) -> GitReview.Target? {
        switch self {
        case .uncommitted:
            nil
        case .branches:
            GitReview.Target(subject: .branch(status.branchName), repository: status.repositoryRootURL)
        case .commit(let hash, _, let repository):
            GitReview.Target(subject: .commit(hash), repository: repository)
        }
    }
}

extension GitRepositoryStatus {
    /// Whether `checkout` is this repository: its main checkout or one of its worktrees.
    func contains(_ checkout: URL) -> Bool {
        let checkout = checkout.standardizedFileURL
        return repositoryRootURL.standardizedFileURL == checkout || mainRepositoryURL == checkout
            || worktrees.contains { $0.path.standardizedFileURL == checkout }
    }
}

/// One repository's changes the Changes tab loads rather than reads from
/// its status: one commit's, or a branch's since it left its base, as a
/// pull request would show them.
@MainActor
@Observable
final class GitReview {
    /// What's reviewed, and in which repository's checkout.
    struct Target: Hashable {
        enum Subject: Hashable {
            case branch(String?)
            case commit(String)
        }

        var subject: Subject
        var repository: URL

        /// Whether the files are compared with the checkout's working tree,
        /// which changes as its files do.
        var readsWorkingTree: Bool {
            if case .branch = subject { true } else { false }
        }
    }

    unowned let project: Project
    let target: Target
    private(set) var files: [GitChangedFile] = []
    /// What the files' diffs are taken between, once they've loaded.
    private(set) var stage: GitDiffStage?
    private(set) var comparison: GitComparison?
    private(set) var isLoading = false
    private(set) var loadError: String?

    init(_ target: Target, in project: Project) {
        self.target = target
        self.project = project
    }

    /// Loads the files.
    func load() async {
        loadError = nil
        isLoading = true
        defer { isLoading = false }
        let root = target.repository
        do {
            switch target.subject {
            case .commit(let hash):
                guard case .files(let commitFiles) = try await project.git(.commitFiles(hash: hash), in: root) else {
                    throw HostClientError.unexpectedReply
                }
                files = commitFiles
                stage = .commit(hash: hash)
            case .branch:
                // Asked on every load: the checkout may have switched branch.
                let base = project.git.base(of: target)
                guard case .comparison(let compared) = try await project.git(.compare(base: base), in: root) else {
                    throw HostClientError.unexpectedReply
                }
                comparison = compared
                files = compared.files
                stage = .comparison(mergeBase: compared.mergeBase, base: compared.base)
            }
        } catch {
            comparison = nil
            stage = nil
            files = []
            loadError = error.localizedDescription
        }
    }
}
