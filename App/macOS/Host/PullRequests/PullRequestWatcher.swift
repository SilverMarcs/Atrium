import Foundation
import Observation
import OSLog

/// The pull requests chats' agents watch, which wake them, through the
/// orchestrator, when something new happens: checks failing or passing,
/// reviews and comments, a merge conflict or falling behind, and the merge
/// or close, which ends the watch. What GitHub shows the signed-in user did
/// during the watching agent's own turns, such as its replies or its own
/// merge, wakes no one: the agent and the user share that login.
///
/// Nothing runs while nothing is watched. A check reads every watched pull
/// request's fingerprint in one GraphQL query, and reads in full only those
/// whose fingerprint changed. A watching chat ending a turn, which is when
/// its agent pushes, merges or closes, brings a check a moment later.
/// Otherwise checks come every two minutes while something changes or GitHub
/// is still working something out, such as running checks, and back off to
/// every ten while nothing does. GitHub's event subscriptions aren't open to
/// `gh`'s token, so there's nothing to listen to instead.
@MainActor
@Observable
final class PullRequestWatcher {
    nonisolated struct Watch: Codable, Sendable, Equatable {
        var taskID: String
        var url: URL
        var seen: WatchedPullRequest.Seen
    }

    private(set) var watches: [Watch] = [] { didSet { save() } }

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let orchestrator: Orchestrator
    /// Takes what full reads find, for the badges of linked pull requests.
    @ObservationIgnored private let tracker: PullRequestTracker
    /// The signed-in user, as GitHub last named them.
    @ObservationIgnored private var viewer: String?
    /// Each session's latest turns, and when the one under way began.
    @ObservationIgnored private var turns: [String: [DateInterval]] = [:]
    @ObservationIgnored private var workingSince: [String: Date] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var nextCheck: Date?
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private var checksAgain = false
    /// Checks in a row that found nothing changing.
    @ObservationIgnored private var quietChecks = 0
    @ObservationIgnored private var isSaveScheduled = false
    @ObservationIgnored private let log = Logger(subsystem: "com.SilverMarcs.Atrium", category: "PullRequests")

    init(orchestrator: Orchestrator, tracker: PullRequestTracker, file: URL) {
        self.orchestrator = orchestrator
        self.tracker = tracker
        self.file = file
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Watch].self, from: data) {
            watches = saved
            schedule(after: .seconds(10))
        }
    }

    func isWatching(_ url: URL, by taskID: String) -> Bool {
        watches.contains { $0.taskID == taskID && $0.url == url }
    }

    /// Starts watching a pull request for a session, from how it is now.
    /// - Returns: The pull request as read.
    func watch(_ url: URL, for taskID: String, isWorking: Bool) async throws -> WatchedPullRequest {
        // The session's turn may have begun before Atrium saw it.
        if isWorking, workingSince[taskID] == nil { workingSince[taskID] = .now }
        guard let pullRequest = try await readInFull([url])[url] else {
            throw IntegrationError(message: "GitHub has no pull request at \(url.absoluteString) that gh can read.")
        }
        guard pullRequest.isOpen else { throw IntegrationError(message: "#\(pullRequest.number) is already \(pullRequest.state.lowercased()).") }
        watches.removeAll { $0.taskID == taskID && $0.url == pullRequest.url }
        watches.append(Watch(taskID: taskID, url: pullRequest.url, seen: pullRequest.baseline))
        quietChecks = 0
        schedule(after: .seconds(120))
        return pullRequest
    }

    /// Stops a session's watches of the pull requests that match.
    /// - Returns: The pull requests no longer watched.
    func unwatch(for taskID: String, where matches: (URL) -> Bool = { _ in true }) -> [URL] {
        let removed = watches.filter { $0.taskID == taskID && matches($0.url) }.map(\.url)
        watches.removeAll { $0.taskID == taskID && matches($0.url) }
        return removed
    }

    /// The session is gone, and its watches with it.
    func remove(_ taskID: String) {
        _ = unwatch(for: taskID)
        turns[taskID] = nil
        workingSince[taskID] = nil
    }

    /// Follows a session's turns: when one ends, its watched pull requests are checked a moment later.
    func observe(_ thread: AgentThread) {
        if thread.status.isWorking {
            if workingSince[thread.id] == nil { workingSince[thread.id] = .now }
        } else if let start = workingSince.removeValue(forKey: thread.id) {
            turns[thread.id, default: []].append(DateInterval(start: start, end: .now))
            turns[thread.id] = turns[thread.id].map { Array($0.suffix(10)) }
            if watches.contains(where: { $0.taskID == thread.id }) {
                quietChecks = 0
                schedule(after: .seconds(5))
            }
        }
    }

    /// Whether something the login did at a time was the watching session's
    /// own doing: the signed-in user's, during one of its turns.
    private func isOwn(_ login: String?, at date: Date?, by taskID: String) -> Bool {
        guard let login, login == viewer, let date else { return false }
        // GitHub's clock and this Mac's differ a little, and a reply lands a moment after the call that made it.
        if let start = workingSince[taskID], date >= start.addingTimeInterval(-10) { return true }
        return (turns[taskID] ?? []).contains { date >= $0.start.addingTimeInterval(-10) && date <= $0.end.addingTimeInterval(60) }
    }

    // MARK: - Checking

    private func schedule(after delay: Duration) {
        guard !watches.isEmpty else {
            timer?.cancel()
            timer = nil
            nextCheck = nil
            return
        }
        let due = Date.now.addingTimeInterval(Double(delay.components.seconds))
        if timer != nil, let nextCheck, nextCheck <= due { return }
        timer?.cancel()
        nextCheck = due
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            timer = nil
            nextCheck = nil
            // Apart from the timer, so a sooner one replacing it doesn't stop gh mid-read.
            Task { await self.check() }
        }
    }

    private func check() async {
        guard !isChecking else {
            checksAgain = true
            return
        }
        isChecking = true
        defer { isChecking = false }
        repeat {
            checksAgain = false
            await checkOnce()
        } while checksAgain
    }

    private func checkOnce() async {
        let urls = Array(Set(watches.map(\.url)))
        guard !urls.isEmpty else { return }
        var changed: [URL] = []
        var isSettling = false
        do {
            for start in stride(from: 0, to: urls.count, by: 50) {
                let batch = Array(urls[start..<min(start + 50, urls.count)])
                let found: [URL: WatchedPullRequest?] = try await GitHubPullRequest.read(batch, fields: WatchedPullRequest.fingerprintFields)
                for case (let url, let pullRequest?) in found {
                    isSettling = isSettling || pullRequest.isSettling
                    if watches.contains(where: { $0.url == url && $0.seen.fingerprint != pullRequest.fingerprint }) { changed.append(url) }
                }
            }
            for start in stride(from: 0, to: changed.count, by: 20) {
                await apply(try await readInFull(Array(changed[start..<min(start + 20, changed.count)])))
            }
        } catch {
            log.info("Couldn't check watched pull requests: \(error.localizedDescription, privacy: .public)")
            schedule(after: .seconds(600))
            return
        }
        quietChecks = changed.isEmpty && !isSettling ? min(quietChecks + 1, 3) : 0
        // 2, 4, 8, then 10 minutes.
        schedule(after: .seconds(min(120 << quietChecks, 600)))
    }

    /// Tells each watching session what's new, and ends the watches of pull requests merged or closed.
    private func apply(_ found: [URL: WatchedPullRequest]) async {
        var wakes: [(taskID: String, pullRequest: WatchedPullRequest, events: [WatchedPullRequest.Event], commentWakes: Int)] = []
        let updated = watches.compactMap { watch in
            guard let pullRequest = found[watch.url] else { return watch }
            let (events, seen) = pullRequest.changes(since: watch.seen) { [self] in isOwn($0, at: $1, by: watch.taskID) }
            if !events.isEmpty { wakes.append((watch.taskID, pullRequest, events, seen.commentWakes)) }
            return pullRequest.isOpen ? Watch(taskID: watch.taskID, url: watch.url, seen: seen) : nil
        }
        if updated != watches { watches = updated }
        for wake in wakes {
            var logs: [Int: String] = [:]
            for case .checksFailed(let checks) in wake.events {
                for job in checks.compactMap(\.job).prefix(2) { logs[job] = await failedLog(job, of: wake.pullRequest) }
            }
            let notice = wake.pullRequest.notice(wake.events, logs: logs, session: wake.taskID, commentWakes: wake.commentWakes)
            orchestrator.notify(wake.taskID, [RelayedMessage.Item(sessionID: nil, agent: "GitHub", text: notice.text, outcome: nil, event: notice.title)])
        }
    }

    /// One response read both ways: as a watch reports on it, and as the tracker shows it.
    private nonisolated struct FullRead: Decodable {
        var watched: WatchedPullRequest
        var summary: GitHubPullRequest

        init(from decoder: any Decoder) throws {
            watched = try WatchedPullRequest(from: decoder)
            summary = try GitHubPullRequest(from: decoder)
        }
    }

    /// Reads pull requests in full, those GitHub found, and hands the tracker their latest.
    private func readInFull(_ urls: [URL]) async throws -> [URL: WatchedPullRequest] {
        if viewer == nil, let login = try? await IntegrationProcess.run("gh", arguments: ["api", "user", "--jq", ".login"]) {
            viewer = String(decoding: login, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let found: [URL: FullRead?] = try await GitHubPullRequest.read(urls, fields: WatchedPullRequest.fullFields)
        let reads = found.compactMapValues { $0 }
        tracker.update(reads.values.map(\.summary))
        return reads.mapValues(\.watched)
    }

    /// The end of a failed job's log, or nil when it's not ready or gh can't read it.
    private func failedLog(_ job: Int, of pullRequest: WatchedPullRequest) async -> String? {
        guard let (owner, name, _) = GitHubPullRequest.location(of: pullRequest.url),
              let output = try? await IntegrationProcess.run(
                "gh", arguments: ["run", "view", "--job", String(job), "--log-failed", "--repo", "\(owner)/\(name)"], timeout: .seconds(30))
        else { return nil }
        let tail = WatchedPullRequest.logTail(String(decoding: output, as: UTF8.self))
        return tail.isEmpty ? nil : tail
    }

    /// Writes once the current change is through.
    private func save() {
        guard !isSaveScheduled else { return }
        isSaveScheduled = true
        Task {
            isSaveScheduled = false
            guard let data = try? JSONEncoder().encode(watches) else { return }
            try? data.write(to: file, options: .atomic)
        }
    }
}
