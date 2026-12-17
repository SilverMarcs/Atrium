import Foundation

/// One repository in a project, seen through one of its checkouts.
nonisolated struct GitRepositoryStatus: Codable, Sendable, Equatable, Identifiable {
    var repositoryRootURL: URL
    var branchName: String?
    var localBranches: [String]
    var worktrees: [GitWorktreeInfo] = []
    var files: [GitChangedFile]
    /// T3 reports edits even when filenames and line counts stay the same.
    var digest: String?
    var uncommittedLines: GitLineCounts
    var aheadCount: Int
    var hasTrackingBranch: Bool
    var canCommit: Bool
    var canPush: Bool
    var remoteAheadCount: Int
    /// The remote branch the branch tracks, e.g. "origin/main".
    var upstreamBranch: String?
    /// The project folder this repository is, spelled as the project lists it.
    var projectFolder: String?

    var isDirty: Bool { !files.isEmpty }
    var changedFileCount: Int { files.count }
    var isSynced: Bool { aheadCount == 0 && remoteAheadCount == 0 }
    var isUnsettled: Bool { isDirty || !isSynced }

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
nonisolated struct GitLineCounts: Codable, Hashable, Sendable {
    var added = 0
    var removed = 0

    var isEmpty: Bool { added == 0 && removed == 0 }
}

nonisolated struct GitWorktreeInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    var path: URL
    /// Short branch name (e.g. "feature"), or nil when detached or bare.
    var branch: String?
    var isMain: Bool = false
    /// True for the worktree whose root the enclosing snapshot represents.
    var isCurrent: Bool = false

    var id: String { path.path }
    var displayName: String { path.lastPathComponent }

    var deletionUnavailableReason: String? {
        if isMain { return "The main worktree cannot be deleted." }
        if isCurrent { return "Switch to another worktree before deleting this one." }
        return nil
    }
}

nonisolated struct GitLogEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String { hash }
    var hash: String
    var shortHash: String
    var date: Date?
    var subject: String
}

nonisolated struct GitChangedFile: Codable, Equatable, Hashable, Identifiable, Sendable {
    var fileURL: URL
    var repositoryRelativePath: String
    var kind: GitChangeKind
    /// Lines it adds and removes, when the host counted them: nil for a
    /// binary file, and where a reply leaves them out.
    var lines: GitLineCounts?
    var previousPath: String?

    var id: String { repositoryRelativePath }
    var name: String { fileURL.lastPathComponent }
}

nonisolated struct GitBranchInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    var name: String
    var isCurrent: Bool
    var upstream: String?
    var isRemote: Bool = false
    var id: String { "\(isRemote ? "remote" : "local")/\(name)" }
}

nonisolated struct GitBranchListing: Codable, Equatable, Sendable {
    var branches: [GitBranchInfo] = []
    var worktrees: [GitWorktreeInfo] = []
    var linkedWorktrees: [GitWorktreeInfo] { worktrees.filter { !$0.isMain } }
    var localBranches: [GitBranchInfo] {
        let checkedOut = Set(linkedWorktrees.compactMap(\.branch))
        return branches.filter { !$0.isRemote && !checkedOut.contains($0.name) }
    }
    var remoteBranches: [GitBranchInfo] { branches.filter(\.isRemote) }
}

nonisolated enum GitDiffStage: Hashable, Codable, Sendable {
    case workingTree
    case commit(hash: String)
    case comparison(mergeBase: String, base: String)
    case pullRequest(url: URL)
}

nonisolated struct GitDiffReference: Hashable, Codable, Sendable {
    var repositoryRootURL: URL
    var fileURL: URL
    var repositoryRelativePath: String
    var stage: GitDiffStage
    var kind: GitChangeKind
    var previousPath: String?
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
    var historyTruncated: Bool
    var files: [GitChangedFile]

    var added: Int { files.reduce(0) { $0 + ($1.lines?.added ?? 0) } }
    var removed: Int { files.reduce(0) { $0 + ($1.lines?.removed ?? 0) } }
}
