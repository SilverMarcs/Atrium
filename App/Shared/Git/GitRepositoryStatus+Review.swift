import Foundation

extension GitRepositoryStatus {
    /// The commits it has to push and pull, as "↑2 ↓1"; nil when in step.
    var syncCounts: String? {
        let ahead = aheadCount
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
