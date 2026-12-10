import Foundation

/// One repository in a project, seen through one of its checkouts.
nonisolated struct GitRepositoryStatus: Codable, Sendable, Equatable, Identifiable {
    var repositoryRootURL: URL
    var branchName: String?
    var localBranches: [String]
    var worktrees: [GitWorktreeInfo] = []
    var stagedFiles: [GitChangedFile]
    var unstagedFiles: [GitChangedFile]
    /// Lines the staged files add and remove.
    var stagedLines = GitLineCounts()
    /// Lines the unstaged files add and remove, untracked files counted as added.
    var unstagedLines = GitLineCounts()
    var unpushedCommits: [GitUnpushedCommit]
    var remoteAheadCount: Int
    /// The remote branch the branch tracks, e.g. "origin/main".
    var upstreamBranch: String?
    /// The project folder this repository is, spelled as the project lists it.
    var projectFolder: String?

    var isDirty: Bool {
        !stagedFiles.isEmpty || !unstagedFiles.isEmpty
    }

    /// Files changed, staged or not; a file partly staged counts once.
    var changedFileCount: Int {
        Set((stagedFiles + unstagedFiles).map(\.repositoryRelativePath)).count
    }

    var hasTrackingBranch: Bool { upstreamBranch != nil }

    /// Whether there's nothing to push or pull.
    var isSynced: Bool { unpushedCommits.isEmpty && remoteAheadCount == 0 }

    /// Whether there's anything to commit, push or pull.
    var isUnsettled: Bool { isDirty || !isSynced }

    /// Lines the staged and unstaged files add and remove together.
    var uncommittedLines: GitLineCounts {
        GitLineCounts(added: stagedLines.added + unstagedLines.added, removed: stagedLines.removed + unstagedLines.removed)
    }

    /// Stable identity for a repository regardless of which worktree is in view:
    /// the main worktree's root. Keeps repo selection intact across worktree switches.
    var mainRepositoryURL: URL {
        guard let main = worktrees.first(where: { $0.isMain }) else { return repositoryRootURL }
        return main.path.standardizedFileURL
    }

    var name: String { mainRepositoryURL.lastPathComponent }

    var id: URL { repositoryRootURL }

    /// The branch it's on, or that it's on none.
    var shownBranch: String { branchName ?? "Detached HEAD" }
}

/// Lines added and removed across some files, binary files left out.
nonisolated struct GitLineCounts: Codable, Equatable, Sendable {
    var added = 0
    var removed = 0

    var isEmpty: Bool { added == 0 && removed == 0 }
}

nonisolated struct GitWorktreeInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    var path: URL
    /// Short branch name (e.g. "feature"), or nil when detached or bare.
    var branch: String?
    /// Checked-out commit hash, or nil for a bare entry.
    var head: String?
    var isBare: Bool = false
    var isDetached: Bool = false
    var isLocked: Bool = false
    /// True for the primary worktree (the original clone). `git worktree list` always
    /// reports it first. Its branch belongs with normal branches, not the linked set.
    var isMain: Bool = false
    /// True for the worktree whose root the enclosing snapshot represents.
    var isCurrent: Bool = false

    var id: String { path.path }
    var displayName: String { path.lastPathComponent }

    var deletionUnavailableReason: String? {
        if isMain || isBare { return "The main worktree cannot be deleted." }
        if isCurrent { return "Switch to another worktree before deleting this one." }
        if isLocked { return "Unlock this worktree before deleting it." }
        return nil
    }
}

nonisolated struct GitUnpushedCommit: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id: String { hash }
    var hash: String
    var message: String
}

nonisolated struct GitLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String { hash }
    var hash: String
    var shortHash: String
    var author: String
    var date: Date?
    var subject: String
}

nonisolated struct GitChangedFile: Codable, Equatable, Hashable, Identifiable, Sendable {
    var fileURL: URL
    var repositoryRelativePath: String
    var kind: GitChangeKind

    var id: String { repositoryRelativePath }
    var name: String { fileURL.lastPathComponent }
}

nonisolated enum PullPreservingResult: String, Codable, Equatable, Sendable {
    case clean
    case wouldConflict
}

nonisolated struct GitBranchInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    var name: String
    var isCurrent: Bool
    var upstream: String?
    var isRemote: Bool = false
    var isMergedIntoCurrentBranch: Bool = false
    var isMergedIntoDefaultBranch: Bool = false

    var id: String { "\(isRemote ? "remote" : "local")/\(name)" }
}

nonisolated struct GitBranchListing: Codable, Equatable, Sendable {
    var branches: [GitBranchInfo] = []
    var worktrees: [GitWorktreeInfo] = []
    /// The default branch merges are checked against, e.g. "main".
    var mergeTarget: String?
    /// Linked worktrees whose commits are all in the default branch and that
    /// have no uncommitted changes.
    var mergedWorktrees: Set<URL> = []

    var linkedWorktrees: [GitWorktreeInfo] { worktrees.filter { !$0.isMain && !$0.isBare } }
    var localBranches: [GitBranchInfo] {
        let checkedOut = Set(linkedWorktrees.compactMap(\.branch))
        return branches.filter { !$0.isRemote && !checkedOut.contains($0.name) }
    }
    var remoteBranches: [GitBranchInfo] { branches.filter(\.isRemote) }

    func isMerged(_ worktree: GitWorktreeInfo) -> Bool {
        mergedWorktrees.contains(worktree.path)
    }

    func deletionUnavailableReason(for branch: GitBranchInfo) -> String? {
        if branch.isRemote { return "Remote branches cannot be deleted here." }
        if branch.isCurrent { return "Switch to another branch before deleting this one." }
        if let worktree = worktrees.first(where: { $0.branch == branch.name }) {
            return "This branch is checked out at \(worktree.path.path). Switch that worktree to another branch or remove the linked worktree first."
        }
        return nil
    }
}

nonisolated enum GitDiffStage: Hashable, Codable, Sendable {
    case staged
    case unstaged
    case commit(hash: String)
    /// A branch's changes since it left its base: from their merge base to
    /// `head`, or to the checkout's working tree when `head` is nil.
    case comparison(mergeBase: String, head: String?)
}

nonisolated struct GitDiffReference: Hashable, Codable, Sendable {
    var repositoryRootURL: URL
    var fileURL: URL
    var repositoryRelativePath: String
    var stage: GitDiffStage
    var kind: GitChangeKind
}

/// The checkout a task's agent works in: a linked worktree of its project's
/// repository, or that repository's main checkout.
nonisolated struct TaskCheckout: Codable, Sendable, Hashable {
    /// Root of the repository's main checkout.
    var repository: URL
    /// Root of the linked worktree, or nil for the main checkout.
    var worktree: URL?
}

/// What a branch or checkout changed since it left its base, as a pull
/// request would show it.
nonisolated struct GitComparison: Codable, Equatable, Sendable {
    /// The base as asked for or chosen, e.g. "origin/develop".
    var base: String
    /// The base's full ref, e.g. "refs/remotes/origin/develop", or the base
    /// itself when it isn't a ref.
    var baseRef: String
    /// Where the compared side left the base; its files are diffed from here.
    var mergeBase: String
    /// Commits on the compared side since the merge base.
    var commitCount: Int
    var files: [GitComparedFile]

    var added: Int { files.reduce(0) { $0 + ($1.added ?? 0) } }
    var removed: Int { files.reduce(0) { $0 + ($1.removed ?? 0) } }
}

nonisolated struct GitComparedFile: Codable, Equatable, Hashable, Identifiable, Sendable {
    var file: GitChangedFile
    /// Lines added and removed, or nil for a binary file.
    var added: Int?
    var removed: Int?

    var id: String { file.id }
}
