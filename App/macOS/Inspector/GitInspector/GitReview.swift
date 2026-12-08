import Foundation
import Observation

/// What the Changes tab shows: every repository's uncommitted changes or
/// each checkout's branch against its base, or one repository's other
/// branch or commit.
enum ChangesScope: Hashable {
    /// Every repository's staged and unstaged changes.
    case uncommitted
    /// Every repository's checkout, with its uncommitted changes, against
    /// the base its branch left.
    case branches
    /// One repository's branch against its base, or one of its commits.
    case review(GitReview.Target)

    /// One of a repository's commits.
    static func commit(_ hash: String, message: String, in repository: URL) -> ChangesScope {
        .review(GitReview.Target(subject: .commit(hash: hash, message: message), repository: repository))
    }

    /// The one repository shown, or nil for all of them.
    var repository: URL? {
        if case .review(let target) = self { target.repository } else { nil }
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
            GitReview.Target(subject: .branch(head: nil), repository: status.repositoryRootURL)
        case .review(let target):
            target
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
            /// `head` is a branch, or nil for the checkout itself with its
            /// uncommitted changes.
            case branch(head: String?)
            case commit(hash: String, message: String)
        }

        var subject: Subject
        var repository: URL

        /// Whether the files are compared with the checkout's working tree,
        /// which changes as its files do.
        var readsWorkingTree: Bool {
            if case .branch(nil) = subject { true } else { false }
        }
    }

    unowned let project: Project
    let target: Target
    private(set) var files: [GitComparedFile] = []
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
            case .commit(let hash, _):
                guard case .files(let commitFiles) = try await project.git(.commitFiles(hash: hash), in: root) else {
                    throw HostClientError.unexpectedReply
                }
                files = commitFiles.map { GitComparedFile(file: $0, added: nil, removed: nil) }
                stage = .commit(hash: hash)
            case .branch(let head):
                // Asked on every load: the checkout may have switched branch.
                let base = project.git.base(of: target)
                guard case .comparison(let compared) = try await project.git(.compare(base: base, head: head), in: root) else {
                    throw HostClientError.unexpectedReply
                }
                comparison = compared
                files = compared.files
                stage = .comparison(mergeBase: compared.mergeBase, head: head)
            }
        } catch {
            files = []
            loadError = error.localizedDescription
        }
    }
}
