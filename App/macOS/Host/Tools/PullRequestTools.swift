import Foundation

/// The tool that lets an agent this Mac runs watch its chat's pull request,
/// to be woken by what happens on it. A subagent's call watches for the chat it works for.
@MainActor
struct PullRequestTools {
    typealias Tool = ToolServer.Tool
    typealias ToolCall = ToolServer.ToolCall
    typealias Failure = ToolServer.Failure

    let watcher: PullRequestWatcher
    let tracker: PullRequestTracker
    let integrations: AgentIntegrationStore

    var tools: [Tool] {
        [
            Tool(
                name: "watch_pull_request",
                description: """
                    Wakes you with what's new on a pull request until it merges or closes: failing or passing checks, \
                    reviews and comments, conflicts, and the merge or close. What you do yourself doesn't wake you.
                    """,
                properties: [
                    "pull_request": ToolSchema.string("URL or number. Defaults to this chat's open pull request."),
                    "stop": ToolSchema.boolean("Stop watching it, or every one without pull_request."),
                ],
                audience: .localAgents, run: watch
            ),
        ]
    }

    private func watch(_ call: ToolCall) async throws -> String {
        guard let taskID = call.caller else { throw Failure("Diffs couldn't tell which of its chats this call comes from.") }
        if call.bool("stop") == true {
            let selector = call.string("pull_request")
            let removed = watcher.unwatch(for: taskID) { selector == nil || $0.absoluteString == selector || $0.lastPathComponent == selector }
            return removed.isEmpty ? "Nothing was watched." : "Stopped watching \(removed.map(\.absoluteString).joined(separator: ", "))."
        }
        let url = try await resolve(call.string("pull_request"), for: taskID)
        let isWorking = integrations.threads.first { $0.id == taskID }?.status.isWorking == true
        let pullRequest = try await watcher.watch(url, for: taskID, isWorking: isWorking)
        tracker.noteOpened([pullRequest.url], by: taskID)
        let checks = pullRequest.fingerprint.checks.map { "checks \($0.lowercased())" } ?? "no checks"
        let review = pullRequest.reviewDecision.map { ", review \($0.lowercased().replacing("_", with: " "))" } ?? ""
        return "Watching #\(pullRequest.number): \(checks)\(review), mergeable \(pullRequest.mergeable.lowercased())."
    }

    /// The pull request a selector names: a URL, or a number among the chat's
    /// pull requests or else in its folder's repository; without one, the
    /// chat's one open pull request, or else the one for its folder's branch.
    private func resolve(_ selector: String?, for taskID: String) async throws -> URL {
        if let selector, let url = URL(string: selector), GitHubPullRequest.location(of: url) != nil { return url }
        let linked = (tracker.linked[taskID] ?? []).filter { selector == nil ? $0.state == .open || $0.state == .draft : "\($0.number)" == selector }
        if linked.count == 1 { return linked[0].url }
        if linked.count > 1 { throw Failure("Give one of \(linked.map(\.url.absoluteString).joined(separator: ", ")).") }
        if let selector, Int(selector) == nil { throw Failure("pull_request takes a GitHub pull request URL or number.") }
        guard let thread = integrations.threads.first(where: { $0.id == taskID }) else { throw Failure("This chat no longer exists.") }
        let output = try? await IntegrationProcess.run(
            "gh", arguments: ["pr", "view"] + (selector.map { [$0] } ?? []) + ["--json", "url", "--jq", ".url"],
            directory: thread.currentDirectory ?? thread.directory, timeout: .seconds(30))
        guard let text = output.map({ String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }),
              let url = URL(string: text), GitHubPullRequest.location(of: url) != nil else {
            throw Failure("Found no pull request for this chat. Give its URL.")
        }
        return url
    }
}
