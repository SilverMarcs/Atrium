import Foundation

/// What a pull request's page shows beyond its badge, as the host read it
/// with `gh`.
nonisolated struct PullRequestDetails: Codable, Sendable, Equatable {
    nonisolated struct Check: Codable, Sendable, Hashable, Identifiable {
        nonisolated enum State: String, Codable, Sendable {
            case passed, failed, pending, skipped
        }

        var name: String
        /// The workflow a GitHub Actions job is part of.
        var workflow: String?
        var state: State
        /// Where its results are.
        var url: URL?

        var id: String { "\(workflow ?? "")/\(name)/\(url?.absoluteString ?? "")" }
    }

    /// Someone's latest review.
    nonisolated struct Review: Codable, Sendable, Hashable {
        nonisolated enum State: String, Codable, Sendable {
            case approved, changesRequested, commented
        }

        var author: String
        var state: State
    }

    nonisolated struct Commit: Codable, Sendable, Hashable, Identifiable {
        var hash: String
        /// The first line of its message.
        var subject: String
        var author: String
        var date: Date?

        var id: String { hash }
    }

    /// Something someone said on it: a comment on the conversation, a review,
    /// or a comment on one of its lines.
    nonisolated struct Comment: Codable, Sendable, Hashable, Identifiable {
        var id: String
        var author: String
        /// Markdown; empty for a review that only approves or asks for changes.
        var body: String
        var date: Date?
        /// Set for a review.
        var review: Review.State?
        /// The file and line a comment on a line is on.
        var path: String?
        var line: Int?
        var url: URL?
    }

    /// Whether GitHub would merge it now.
    nonisolated enum Mergeability: String, Codable, Sendable {
        case clean
        /// It conflicts with the branch it merges into.
        case conflicting
        /// The branch it merges into moved on, and the repository asks for it to be up to date.
        case behind
        /// Something the repository requires is missing, such as an approval or a passing check.
        case blocked
        /// Checks that aren't required are failing.
        case unstable
        /// GitHub is still working it out.
        case unknown
    }

    /// What its author wrote about it, in Markdown; empty when they wrote nothing.
    var body: String
    var additions: Int
    var deletions: Int
    var changedFiles: Int
    var checks: [Check]
    var reviews: [Review]
    var mergeability: Mergeability
    /// Oldest first.
    var commits: [Commit]
    /// Oldest first.
    var comments: [Comment]
    /// The ways its repository lets it merge, the one the user last used first.
    var mergeMethods: [PullRequestMergeMethod]
    /// Whether its repository deletes a branch once its pull request merges.
    var deletesBranchOnMerge: Bool
}
