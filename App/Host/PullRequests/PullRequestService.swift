import Foundation

/// Reads a pull request in full for its tab, and changes it on GitHub, with
/// `gh`. What a read finds goes to the tracker too, so the badges of the
/// tasks it's linked to follow.
@MainActor
struct PullRequestService {
    let tracker: PullRequestTracker

    func perform(_ action: PullRequestAction, on url: URL) async -> HostReply {
        guard let (owner, name, number) = GitHubPullRequest.location(of: url) else {
            return .failed(message: "That isn’t a pull request on GitHub.")
        }
        let repository = "\(owner)/\(name)"
        do {
            guard let (command, flags) = action.command else {
                return .pullRequest(try await details(of: number, in: repository))
            }
            // By number in its repository, so a merge never touches a checkout's branches.
            _ = try await IntegrationProcess.run(
                "gh", arguments: ["pr", command, "\(number)", "--repo", repository] + flags, timeout: .seconds(60))
            // Done on GitHub either way: the tab's next read catches up when this one fails.
            guard let details = try? await details(of: number, in: repository) else { return .done }
            return .pullRequest(details)
        } catch {
            return .failed(message: error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func details(of number: Int, in repository: String) async throws -> PullRequestDetails {
        async let pullRequestOutput = IntegrationProcess.run(
            "gh", arguments: ["pr", "view", "\(number)", "--repo", repository, "--json", GitHubPullRequestDetails.fields],
            timeout: .seconds(30))
        async let repositoryOutput = IntegrationProcess.run(
            "gh", arguments: ["repo", "view", repository, "--json", GitHubRepositorySettings.fields], timeout: .seconds(30))
        // `gh pr view` leaves out comments on lines, so they come from the REST API, each page an array.
        async let lineCommentsOutput = IntegrationProcess.run(
            "gh", arguments: ["api", "repos/\(repository)/pulls/\(number)/comments?per_page=100", "--paginate", "--slurp"],
            timeout: .seconds(30))
        let pullRequestData = try await pullRequestOutput
        let settings = try GitHubPullRequest.decoder.decode(GitHubRepositorySettings.self, from: try await repositoryOutput)
        // Without them the rest of the page still shows.
        let lineComments = (try? await lineCommentsOutput).flatMap {
            try? GitHubPullRequest.decoder.decode([[GitHubLineComment]].self, from: $0)
        } ?? []
        let read = try GitHubPullRequest.decoder.decode(GitHubPullRequestDetails.self, from: pullRequestData)
        tracker.update([read.badge])
        return read.details(settings: settings, lineComments: lineComments.flatMap(\.self))
    }
}

private extension PullRequestAction {
    /// The `gh pr` command that does it, and its flags; nil for a read.
    var command: (String, [String])? {
        switch self {
        case .details: nil
        case .markReady: ("ready", [])
        case .convertToDraft: ("ready", ["--undo"])
        case .merge(let method, let deleteBranch): ("merge", ["--\(method.rawValue)"] + (deleteBranch ? ["--delete-branch"] : []))
        case .close: ("close", [])
        case .reopen: ("reopen", [])
        }
    }
}

/// A pull request as `gh pr view --json` describes it for its tab.
private nonisolated struct GitHubPullRequestDetails: Decodable {
    /// The badge's fields, which the tracker takes, and the tab's.
    static let fields = GitHubPullRequest.fields
        + ",body,additions,deletions,changedFiles,latestReviews,mergeable,mergeStateStatus,commits,comments,reviews"

    struct User: Decodable {
        var login: String?
        var name: String?
    }

    /// A check run, or a commit status, which names its fields differently.
    struct Check: Decodable {
        var name: String?
        var context: String?
        var workflowName: String?
        var status: String?
        var conclusion: String?
        var state: String?
        var detailsUrl: String?
        var targetUrl: String?
    }

    struct Review: Decodable {
        var id: String
        var author: User?
        var body: String
        var state: String
        var submittedAt: Date?
    }

    /// A comment on the conversation.
    struct Comment: Decodable {
        var id: String
        var author: User?
        var body: String
        var createdAt: Date?
        var url: String?
    }

    struct Commit: Decodable {
        var oid: String
        var messageHeadline: String
        var authors: [User]
        var committedDate: Date?
    }

    var number: Int
    var title: String
    var url: URL
    var state: String
    var isDraft: Bool
    var headRefName: String
    var baseRefName: String
    var reviewDecision: String?
    var closedAt: Date?
    var body: String?
    var additions: Int
    var deletions: Int
    var changedFiles: Int
    var statusCheckRollup: [Check]?
    /// Each reviewer's last review.
    var latestReviews: [Review]?
    var mergeable: String
    var mergeStateStatus: String
    var commits: [Commit]
    var comments: [Comment]?
    /// Every review submitted.
    var reviews: [Review]?

    /// What the tracker reads for a badge. `gh pr view` lists commits where
    /// the tracker's GraphQL reads the last one's checks, so it's built here.
    var badge: GitHubPullRequest {
        GitHubPullRequest(
            number: number, title: title, url: url, state: state, isDraft: isDraft, headRefName: headRefName,
            baseRefName: baseRefName, reviewDecision: reviewDecision,
            statusCheckRollup: statusCheckRollup?.map { .init(status: $0.status, conclusion: $0.conclusion, state: $0.state) },
            closedAt: closedAt)
    }

    func details(settings: GitHubRepositorySettings, lineComments: [GitHubLineComment]) -> PullRequestDetails {
        PullRequestDetails(
            // Trimmed, so a body of blank lines counts as none.
            body: body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            additions: additions,
            deletions: deletions,
            changedFiles: changedFiles,
            checks: (statusCheckRollup ?? []).map(\.check),
            reviews: (latestReviews ?? []).compactMap(\.review),
            mergeability: mergeability,
            commits: commits.map {
                let author = $0.authors.first
                return PullRequestDetails.Commit(
                    hash: $0.oid, subject: $0.messageHeadline,
                    author: author?.login.flatMap { $0.isEmpty ? nil : $0 } ?? author?.name ?? "", date: $0.committedDate)
            },
            comments: allComments(lineComments: lineComments),
            mergeMethods: settings.mergeMethods,
            deletesBranchOnMerge: settings.deleteBranchOnMerge)
    }

    /// Conversation comments, reviews and comments on lines, oldest first.
    /// A review that only holds comments on lines is left out: they show on their own.
    private func allComments(lineComments: [GitHubLineComment]) -> [PullRequestDetails.Comment] {
        let conversation = (comments ?? []).map {
            PullRequestDetails.Comment(
                id: $0.id, author: $0.author?.login ?? "", body: $0.body, date: $0.createdAt,
                url: $0.url.flatMap(URL.init(string:)))
        }
        let reviews = (reviews ?? []).compactMap { review -> PullRequestDetails.Comment? in
            guard let state = review.reviewState, state != .commented || !review.body.isEmpty else { return nil }
            return PullRequestDetails.Comment(
                id: review.id, author: review.author?.login ?? "", body: review.body, date: review.submittedAt,
                review: state)
        }
        let lines = lineComments.map {
            PullRequestDetails.Comment(
                id: String($0.id), author: $0.user?.login ?? "", body: $0.body, date: $0.createdAt,
                path: $0.path, line: $0.line ?? $0.originalLine, url: $0.htmlUrl.flatMap(URL.init(string:)))
        }
        return (conversation + reviews + lines).sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    private var mergeability: PullRequestDetails.Mergeability {
        if mergeable == "CONFLICTING" { return .conflicting }
        return switch mergeStateStatus {
        case "CLEAN", "HAS_HOOKS", "DRAFT": .clean
        case "DIRTY": .conflicting
        case "BEHIND": .behind
        case "BLOCKED": .blocked
        case "UNSTABLE": .unstable
        default: .unknown
        }
    }
}

private nonisolated extension GitHubPullRequestDetails.Check {
    var check: PullRequestDetails.Check {
        let result = conclusion ?? state ?? ""
        let state: PullRequestDetails.Check.State = if GitHubPullRequest.failed.contains(result) {
            .failed
        } else if ["SKIPPED", "NEUTRAL", "STALE"].contains(result) {
            .skipped
        } else if result == "SUCCESS" {
            .passed
        } else {
            .pending
        }
        let workflow = workflowName.flatMap { $0.isEmpty ? nil : $0 }
        return PullRequestDetails.Check(
            name: name ?? context ?? "", workflow: workflow, state: state, url: (detailsUrl ?? targetUrl).flatMap(URL.init(string:)))
    }
}

private nonisolated extension GitHubPullRequestDetails.Review {
    /// Nil for a review that's only pending or was dismissed.
    var reviewState: PullRequestDetails.Review.State? {
        switch state {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "COMMENTED": .commented
        default: nil
        }
    }

    var review: PullRequestDetails.Review? {
        guard let reviewState, let login = author?.login else { return nil }
        return PullRequestDetails.Review(author: login, state: reviewState)
    }
}

/// A comment on one of a pull request's lines, as GitHub's REST API describes it.
private nonisolated struct GitHubLineComment: Decodable {
    struct User: Decodable { var login: String }

    var id: Int
    var user: User?
    var body: String
    var path: String?
    /// Nil once the line is gone from the latest diff.
    var line: Int?
    var originalLine: Int?
    var createdAt: Date?
    var htmlUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, user, body, path, line
        case originalLine = "original_line"
        case createdAt = "created_at"
        case htmlUrl = "html_url"
    }
}

/// How a repository lets its pull requests merge, as `gh repo view --json` describes it.
private nonisolated struct GitHubRepositorySettings: Decodable {
    static let fields = "squashMergeAllowed,mergeCommitAllowed,rebaseMergeAllowed,deleteBranchOnMerge,viewerDefaultMergeMethod"

    var squashMergeAllowed: Bool
    var mergeCommitAllowed: Bool
    var rebaseMergeAllowed: Bool
    var deleteBranchOnMerge: Bool
    var viewerDefaultMergeMethod: String?

    var mergeMethods: [PullRequestMergeMethod] {
        let allowed = PullRequestMergeMethod.allCases.filter { method in
            switch method {
            case .squash: squashMergeAllowed
            case .merge: mergeCommitAllowed
            case .rebase: rebaseMergeAllowed
            }
        }
        let preferred = viewerDefaultMergeMethod.flatMap { PullRequestMergeMethod(rawValue: $0.lowercased()) }
        return allowed.sorted { $0 == preferred && $1 != preferred }
    }
}
