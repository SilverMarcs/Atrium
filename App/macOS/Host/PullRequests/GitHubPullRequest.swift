import Foundation

/// A pull request as `gh pr list --json` or GitHub's GraphQL API describes it.
nonisolated struct GitHubPullRequest: Decodable, Sendable {
    /// The fields asked for, which are all `gh` returns.
    static let fields = "number,title,url,state,isDraft,headRefName,baseRefName,reviewDecision,statusCheckRollup,closedAt"

    struct Check: Decodable, Sendable {
        /// A check run's progress and result.
        var status: String?
        var conclusion: String?
        /// A commit status's state, which stands for both.
        var state: String?
    }

    /// The head commit, whose checks GraphQL sums up in one state.
    struct Commits: Decodable, Sendable {
        struct Node: Decodable, Sendable {
            struct Commit: Decodable, Sendable {
                struct Rollup: Decodable, Sendable { var state: String }
                var statusCheckRollup: Rollup?
            }
            var commit: Commit
        }
        var nodes: [Node]
    }

    var number: Int
    var title: String
    var url: URL
    var state: String
    var isDraft: Bool
    var headRefName: String
    var baseRefName: String
    var reviewDecision: String?
    var statusCheckRollup: [Check]?
    var commits: Commits?
    var closedAt: Date?

    static func decode(_ data: Data) throws -> [GitHubPullRequest] {
        try decoder.decode([GitHubPullRequest].self, from: data)
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    var isOpen: Bool { state == "OPEN" }

    var pullRequest: PullRequest {
        // github.com/<owner>/<name>/pull/<number>
        let path = url.pathComponents.dropFirst()
        return PullRequest(
            url: url, number: number, title: title, repository: path.prefix(2).joined(separator: "/"),
            branch: headRefName, base: baseRefName, state: pullRequestState, checks: checks, review: review)
    }

    private var pullRequestState: PullRequest.State {
        switch state {
        case "MERGED": .merged
        case "CLOSED": .closed
        default: isDraft ? .draft : .open
        }
    }

    private var review: PullRequest.Review? {
        switch reviewDecision {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "REVIEW_REQUIRED": .required
        default: nil
        }
    }

    /// Failing if any check failed, running if any hasn't finished, nil when there are none.
    private var checks: PullRequest.Checks? {
        if let commits {
            return switch commits.nodes.last?.commit.statusCheckRollup?.state {
            case "FAILURE", "ERROR": .failing
            case "PENDING", "EXPECTED": .pending
            case "SUCCESS": .passing
            default: nil
            }
        }
        let checks = statusCheckRollup ?? []
        guard !checks.isEmpty else { return nil }
        if checks.contains(where: { Self.failed.contains($0.conclusion ?? "") || Self.failed.contains($0.state ?? "") }) { return .failing }
        let running: Set = ["PENDING", "EXPECTED", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED"]
        if checks.contains(where: { running.contains($0.status ?? "") || running.contains($0.state ?? "") }) { return .pending }
        return .passing
    }

    /// The conclusions of check runs, and states of commit statuses, that fail.
    static let failed: Set = ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"]
}

// MARK: - Reading several at once

nonisolated extension GitHubPullRequest {
    /// The fields GraphQL reads a pull request with.
    static let graphQLFields = "number title url state isDraft headRefName baseRefName reviewDecision closedAt "
        + "commits(last:1){nodes{commit{statusCheckRollup{state}}}}"

    /// Reads the pull requests at `urls` with one GraphQL query of `fields`,
    /// given each one's number, as `T`; nil for one GitHub didn't find. URLs
    /// that aren't GitHub pull requests are left out.
    static func read<T: Decodable>(_ urls: [URL], fields: (Int) -> String = { _ in Self.graphQLFields }) async throws -> [URL: T?] {
        let (query, aliases) = query(reading: urls, fields: fields)
        guard !aliases.isEmpty else { return [:] }
        // GitHub can return data for the other pull requests alongside an alias error.
        let output = try await IntegrationProcess.run(
            "gh", arguments: ["api", "graphql", "-f", "query=\(query)"], timeout: .seconds(30), acceptedExitCodes: [0, 1])
        return try decode(output, aliases: aliases)
    }

    /// One GraphQL query reading `fields` of the pull requests at `urls`, and the URL each of its aliases reads.
    static func query(reading urls: [URL], fields: (Int) -> String) -> (query: String, aliases: [String: URL]) {
        var aliases: [String: URL] = [:]
        var reads: [String] = []
        for url in urls {
            guard let (owner, name, number) = location(of: url) else { continue }
            let alias = "p\(reads.count)"
            aliases[alias] = url
            reads.append(#"\#(alias):repository(owner:"\#(owner)",name:"\#(name)"){pullRequest(number:\#(number)){\#(fields(number))}}"#)
        }
        return ("query{\(reads.joined(separator: " "))}", aliases)
    }

    /// The owner, repository name and number of a GitHub pull request's URL,
    /// with names safe to put in a query.
    static func location(of url: URL) -> (owner: String, name: String, number: Int)? {
        let path = Array(url.pathComponents.dropFirst())
        guard url.host() == "github.com", path.count == 4, path[2] == "pull", let number = Int(path[3]),
              path[0].wholeMatch(of: /[\w.-]+/) != nil, path[1].wholeMatch(of: /[\w.-]+/) != nil else { return nil }
        return (path[0], path[1], number)
    }

    /// The pull requests a query's response holds, by the URL each alias read;
    /// nil for one GitHub didn't find. Throws when the response has no data.
    static func decode<T: Decodable>(_ data: Data, aliases: [String: URL]) throws -> [URL: T?] {
        guard let read = try decoder.decode(GraphQLResponse<T>.self, from: data).data else {
            throw CocoaError(.coderValueNotFound)
        }
        var found: [URL: T?] = [:]
        for (alias, url) in aliases {
            found[url] = .some((read[alias] ?? nil)?.pullRequest)
        }
        return found
    }
}

/// A GraphQL response reading pull requests by alias, each as `T`.
private nonisolated struct GraphQLResponse<T: Decodable>: Decodable {
    struct Repository: Decodable { var pullRequest: T? }
    var data: [String: Repository?]?
}
