import Foundation

/// A pull request a chat watches, as GitHub's GraphQL API reads it: either
/// just enough to tell whether anything changed (`fingerprint`), or in full,
/// with its checks, latest comments and reviews, to tell what did.
nonisolated struct WatchedPullRequest: Decodable, Sendable {
    struct Actor: Decodable, Sendable { var login: String }
    struct Count: Decodable, Sendable { var totalCount: Int }

    struct Comment: Decodable, Sendable {
        var author: Actor?
        var createdAt: Date
        var body: String
        var url: URL?
    }

    struct Review: Decodable, Sendable {
        struct Comment: Decodable, Sendable {
            var path: String
            var line: Int?
            var body: String
        }
        struct Comments: Decodable, Sendable { var nodes: [Comment] }
        var author: Actor?
        var state: String
        var submittedAt: Date?
        var body: String
        var url: URL?
        var comments: Comments?
    }

    struct Comments: Decodable, Sendable {
        var totalCount: Int
        var nodes: [Comment]?
    }

    struct Reviews: Decodable, Sendable {
        var totalCount: Int
        var nodes: [Review]?
    }

    /// A check run (`name`, `status`, `conclusion`, `databaseId`: its job) or a commit status (`context`, `state`).
    struct Check: Decodable, Sendable {
        var name: String?
        var status: String?
        var conclusion: String?
        var databaseId: Int?
        var context: String?
        var state: String?
        var isRequired: Bool?

        var title: String { name ?? context ?? "check" }
        var isPending: Bool { status.map { $0 != "COMPLETED" } ?? (state == "PENDING" || state == "EXPECTED") }
        var hasFailed: Bool { GitHubPullRequest.failed.contains(conclusion ?? "") || GitHubPullRequest.failed.contains(state ?? "") }
    }

    struct Commits: Decodable, Sendable {
        struct Node: Decodable, Sendable {
            struct Commit: Decodable, Sendable {
                struct Rollup: Decodable, Sendable {
                    struct Contexts: Decodable, Sendable { var nodes: [Check] }
                    var state: String
                    var contexts: Contexts?
                }
                var statusCheckRollup: Rollup?
            }
            var commit: Commit
        }
        var nodes: [Node]
    }

    struct ClosedEvents: Decodable, Sendable {
        struct Node: Decodable, Sendable { var actor: Actor? }
        var nodes: [Node]
    }

    var url: URL
    var number: Int
    var title: String
    var state: String
    var headRefOid: String
    var baseRefName: String
    var mergeable: String
    var mergeStateStatus: String?
    var reviewDecision: String?
    var comments: Comments
    var reviews: Reviews
    var commits: Commits
    var mergedAt: Date?
    var closedAt: Date?
    var mergedBy: Actor?
    var timelineItems: ClosedEvents?

    /// What changes when anything a watch reports on does.
    struct Fingerprint: Codable, Sendable, Equatable {
        var state: String
        var head: String
        var checks: String?
        var review: String?
        var mergeable: String
        var mergeState: String?
        var comments: Int
        var reviews: Int
    }

    var fingerprint: Fingerprint {
        Fingerprint(
            state: state, head: headRefOid, checks: rollup?.state, review: reviewDecision, mergeable: mergeable,
            mergeState: mergeStateStatus, comments: comments.totalCount, reviews: reviews.totalCount)
    }

    var isOpen: Bool { state == "OPEN" }

    /// Whether GitHub is still working something out: checks running, or whether it merges cleanly.
    var isSettling: Bool {
        isOpen && (["PENDING", "EXPECTED"].contains(rollup?.state ?? "") || mergeable == "UNKNOWN" || mergeStateStatus == "UNKNOWN")
    }

    private var rollup: Commits.Node.Commit.Rollup? { commits.nodes.last?.commit.statusCheckRollup }
    var checks: [Check] { rollup?.contexts?.nodes ?? [] }

    /// Whether the checks a merge needs have passed: the required ones, or
    /// every one when none is required. False when there are none.
    var requiredChecksPassed: Bool {
        let required = checks.filter { $0.isRequired == true }
        if required.isEmpty { return rollup?.state == "SUCCESS" }
        return !required.contains { $0.isPending || $0.hasFailed }
    }
}

// MARK: - Reading

nonisolated extension WatchedPullRequest {
    private static let fields = "url number title state isDraft headRefName headRefOid baseRefName mergeable mergeStateStatus "
        + "reviewDecision closedAt "

    /// Just enough to tell whether anything changed.
    static func fingerprintFields(_ number: Int) -> String {
        fields + "comments{totalCount} reviews{totalCount} commits(last:1){nodes{commit{statusCheckRollup{state}}}}"
    }

    /// Everything a watch reports on, which holds what `GitHubPullRequest` reads too.
    static func fullFields(_ number: Int) -> String {
        fields + "mergedAt mergedBy{login} "
            + "comments(last:20){totalCount nodes{author{login} createdAt body url}} "
            + "reviews(last:20){totalCount nodes{author{login} state submittedAt body url comments(first:10){nodes{path line body}}}} "
            + "timelineItems(last:1,itemTypes:[CLOSED_EVENT]){nodes{...on ClosedEvent{actor{login}}}} "
            + "commits(last:1){nodes{commit{statusCheckRollup{state contexts(first:50){nodes{"
            + "...on CheckRun{name status conclusion databaseId isRequired(pullRequestNumber:\(number))} "
            + "...on StatusContext{context state isRequired(pullRequestNumber:\(number))}}}}}}}"
    }
}

// MARK: - What changed

nonisolated extension WatchedPullRequest {
    /// What a watch has already told its agent about, or saw when it began.
    struct Seen: Codable, Sendable, Equatable {
        var fingerprint: Fingerprint
        /// When the newest comment or review it has seen was written.
        var lastActivity: Date
        /// Checks reported failing on the head commit.
        var failed: Set<String> = []
        /// Whether the checks a merge needs passed on the head commit.
        var passed: Bool
        /// Wakes in a row that brought only comments or reviews.
        var commentWakes = 0
    }

    /// A failing check, with the job whose log has the failure when it's a check run.
    struct FailedCheck: Sendable, Equatable {
        var name: String
        var job: Int?
    }

    enum Event: Sendable, Equatable {
        case checksFailed([FailedCheck])
        case checksPassed
        case reviewed(by: String, state: String, body: String, comments: [String], url: URL?)
        case commented(by: String, body: String, url: URL?)
        case conflicts(base: String)
        case behind(base: String)
        case merged
        case closed

        var isComment: Bool {
            switch self {
            case .reviewed, .commented: true
            default: false
            }
        }

        /// Whether the agent handles it alone, so a settled or snoozed chat
        /// stays so. What people say, and a close without a merge, may need the user.
        var isRoutine: Bool {
            switch self {
            case .checksFailed, .checksPassed, .conflicts, .behind, .merged: true
            case .reviewed, .commented, .closed: false
            }
        }
    }

    /// Wakes in a row that bring only comments, after which comments wait for
    /// another kind of event or a new push, so two bots can't reply to each other forever.
    static let commentWakeLimit = 3

    /// What a watch starts from: everything as it is now counts as seen.
    var baseline: Seen {
        let activity = (comments.nodes ?? []).map(\.createdAt) + (reviews.nodes ?? []).compactMap(\.submittedAt)
        return Seen(
            fingerprint: fingerprint, lastActivity: activity.max() ?? .distantPast,
            failed: Set(checks.filter(\.hasFailed).map(\.title)), passed: requiredChecksPassed)
    }

    /// The events since `seen`, and what's seen after them. `isOwn` tells
    /// whether something a login did at a time was the watching agent's own
    /// doing, which wakes no one. Comments past the limit of wakes in a row are
    /// seen without waking.
    func changes(since seen: Seen, isOwn: (String?, Date?) -> Bool) -> (events: [Event], seen: Seen) {
        var events: [Event] = []
        var next = baseline
        next.commentWakes = seen.commentWakes
        let sameHead = seen.fingerprint.head == headRefOid

        if isOpen {
            let failing = checks.filter(\.hasFailed)
            let newlyFailing = failing.filter { !sameHead || !seen.failed.contains($0.title) }
            if !newlyFailing.isEmpty {
                events.append(.checksFailed(newlyFailing.map { FailedCheck(name: $0.title, job: $0.databaseId) }))
            }
            if requiredChecksPassed, !(sameHead && seen.passed) { events.append(.checksPassed) }
            if mergeable == "CONFLICTING", seen.fingerprint.mergeable != "CONFLICTING" { events.append(.conflicts(base: baseRefName)) }
            if mergeStateStatus == "BEHIND", seen.fingerprint.mergeState != "BEHIND" { events.append(.behind(base: baseRefName)) }
        } else if seen.fingerprint.state == "OPEN" {
            let wasMerged = state == "MERGED"
            let closer = wasMerged ? mergedBy?.login : timelineItems?.nodes.last?.actor?.login
            if !isOwn(closer, wasMerged ? mergedAt : closedAt) { events.append(wasMerged ? .merged : .closed) }
        }

        var activity: [(Date, Event)] = []
        for comment in comments.nodes ?? [] where comment.createdAt > seen.lastActivity && !isOwn(comment.author?.login, comment.createdAt) {
            activity.append((comment.createdAt, .commented(by: comment.author?.login ?? "someone", body: comment.body, url: comment.url)))
        }
        for review in reviews.nodes ?? [] {
            guard let submitted = review.submittedAt, submitted > seen.lastActivity, review.state != "PENDING",
                  !isOwn(review.author?.login, submitted) else { continue }
            let comments = (review.comments?.nodes ?? []).map { "`\($0.path)\($0.line.map { ":\($0)" } ?? "")`: \($0.body)" }
            activity.append((submitted, .reviewed(by: review.author?.login ?? "someone", state: review.state, body: review.body,
                                                  comments: comments, url: review.url)))
        }
        let commentEvents = activity.sorted { $0.0 < $1.0 }.map(\.1)

        if !sameHead { next.commentWakes = 0 }
        if !events.isEmpty {
            next.commentWakes = 0
            events += commentEvents
        } else if !commentEvents.isEmpty, next.commentWakes < Self.commentWakeLimit {
            next.commentWakes += 1
            events = commentEvents
        }
        return (events, next)
    }
}

// MARK: - Telling the agent

nonisolated extension WatchedPullRequest {
    /// Longest comment or review body quoted in a wake.
    private static let bodyLimit = 1_500

    /// A short title for the wake, as its step reads in the chat, and what it tells the agent. `logs`
    /// holds the end of each failed job's log.
    func notice(_ events: [Event], logs: [Int: String] = [:], session: String, commentWakes: Int) -> (title: String, text: String) {
        var labels: [String] = []
        var lines: [String] = []
        for event in events {
            switch event {
            case .checksFailed(let checks):
                labels.append("checks failed")
                var line = "- Checks failed: \(checks.map(\.name).joined(separator: ", "))."
                for check in checks {
                    guard let log = check.job.flatMap({ logs[$0] }) else { continue }
                    line += "\n\n  The end of \(check.name)’s failed log:\n\n```\n\(log)\n```"
                }
                if checks.contains(where: { $0.job.flatMap { logs[$0] } == nil }) {
                    line += "\n  `gh pr checks \(number)` and `gh run view --log-failed` show the rest."
                }
                lines.append(line)
            case .checksPassed:
                labels.append("checks passed")
                lines.append("- The checks it needs to merge have passed.")
            case .reviewed(let author, let state, let body, let comments, let url):
                labels.append(state == "CHANGES_REQUESTED" ? "changes requested" : "review")
                let verdict = switch state {
                case "APPROVED": "approved it"
                case "CHANGES_REQUESTED": "requested changes"
                case "DISMISSED": "left a review, since dismissed"
                default: "commented in a review"
                }
                var line = "- \(author) \(verdict)\(url.map { " (\($0.absoluteString))" } ?? ""):"
                if !body.isEmpty { line += "\n" + Self.quoted(body) }
                for comment in comments { line += "\n  - " + Self.shortened(comment).replacing("\n", with: "\n    ") }
                lines.append(line)
            case .commented(let author, let body, let url):
                labels.append("comment")
                lines.append("- \(author) commented\(url.map { " (\($0.absoluteString))" } ?? ""):\n" + Self.quoted(body))
            case .conflicts(let base):
                labels.append("merge conflict")
                lines.append("- It has merge conflicts with \(base).")
            case .behind(let base):
                labels.append("behind \(base)")
                lines.append("- It's behind \(base), which must be merged in before it can merge.")
            case .merged:
                labels.append("merged")
                lines.append("""
                    - It was merged, which ends this watch. Diffs asks you to clean up everything this work left behind, \
                    such as its worktree, local branch, processes and scratch files, but nothing uncommitted or unmerged \
                    (leave that and say what's left), then settle this chat with update_session (session \(session)).
                    """)
            case .closed:
                labels.append("closed")
                lines.append("- It was closed without merging, which ends this watch. Decide whether anything needs doing.")
            }
        }
        if commentWakes == Self.commentWakeLimit, events.allSatisfy(\.isComment) {
            lines.append("- Further comments won't wake you until it gets a new push or another kind of update.")
        }
        var unique: [String] = []
        for label in labels where !unique.contains(label) { unique.append(label) }
        let text = "Pull request #\(number) “\(title.replacing("\n", with: " "))” (\(url.absoluteString)), which you watch:\n\n"
            + lines.joined(separator: "\n")
        return ("#\(number) " + unique.joined(separator: ", "), text)
    }

    private static func quoted(_ text: String) -> String {
        shortened(text).split(separator: "\n", omittingEmptySubsequences: false).map { "  > " + $0 }.joined(separator: "\n")
    }

    private static func shortened(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > bodyLimit ? String(text.prefix(bodyLimit)) + "…" : text
    }

    /// The last lines of `gh run view --log-failed` output, without each
    /// line's job, step and timestamp columns or terminal colors.
    static func logTail(_ output: String, lines count: Int = 40, limit: Int = 3_000) -> String {
        let lines = output.split(whereSeparator: \.isNewline).suffix(count).map { line in
            var text = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).last.map(String.init) ?? ""
            text = text.replacing(/^\u{FEFF}?\d{4}-\d\d-\d\dT[\d:.]+Z ?/, with: "").replacing(/\u{1B}\[[0-9;]*[A-Za-z]/, with: "")
            return text
        }
        let tail = lines.joined(separator: "\n")
        return tail.count > limit ? "…" + tail.suffix(limit) : tail
    }
}
