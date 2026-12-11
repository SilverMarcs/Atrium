import Foundation

extension GitRepositoryStatus {
    /// The commits it has to push and pull, as "↑2 ↓1"; nil when in step.
    var syncCounts: String? {
        let ahead = unpushedCommits.count
        let behind = remoteAheadCount
        let counts = [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil].compactMap(\.self)
        return counts.isEmpty ? nil : counts.joined(separator: " ")
    }

    /// What its uncommitted changes add and remove and its sync counts, as
    /// "+27 −3 · ↑2"; nil when there's neither.
    var changeSummary: String? {
        let lines = uncommittedLines
        let parts = [lines.isEmpty ? nil : LineCounts.string(added: lines.added, removed: lines.removed), syncCounts].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Its branch and sync counts, as "main · ↑2 ↓1".
    var branchSummary: String {
        ([shownBranch] + [syncCounts].compactMap(\.self)).joined(separator: " · ")
    }
}

extension HostClient {
    /// The base of the pull request a branch of `status`'s repository is the
    /// head of, in any of the host's tasks: as a local branch when the
    /// repository has one by that name, else as its remote's. Nil when no
    /// pull request has the branch, leaving the host to tell the base it most
    /// likely left.
    func pullRequestBase(of branch: String, in status: GitRepositoryStatus) -> String? {
        guard let pullRequest = tasks?.tasks.lazy.flatMap(\.pullRequests).first(where: {
                  $0.branch == branch && $0.base != nil && $0.local?.repository == status.mainRepositoryURL
              }),
              let base = pullRequest.base, let remote = pullRequest.local?.remote else { return nil }
        return status.localBranches.contains(base) ? base : "\(remote)/\(base)"
    }
}
