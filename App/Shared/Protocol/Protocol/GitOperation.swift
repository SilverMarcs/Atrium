import Foundation

/// The T3 source control operations exposed in Diffs.
nonisolated enum GitOperation: Codable, Sendable {
    case status
    case initialize
    case commit(message: String, branch: String, paths: [String])
    case push(branch: String)
    case pull
    case refreshStatus(localOnly: Bool)
    case switchBranch(String)
    case createBranch(String)
    case log
    case commitFiles(hash: String)
    case compare(base: String?)
    case branches
    case deleteWorktree(URL)
    case diff(GitDiffReference)
}

nonisolated enum GitReply: Codable, Sendable {
    case done
    case status(GitRepositoryStatus)
    case files([GitChangedFile])
    case comparison(GitComparison)
    case log([GitLogEntry])
    case branches(GitBranchListing)
    case diff(DiffFilePresentation)
}
