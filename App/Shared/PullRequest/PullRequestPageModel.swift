import Foundation
import Observation

/// What a pull request's page reads from GitHub and its repository, and
/// the changes it makes on GitHub, through the chat's host.
@MainActor
@Observable
final class PullRequestPageModel {
    /// What its page shows under its header.
    enum Segment: CaseIterable {
        case overview, files, commits, comments

        var title: String {
            switch self {
            case .overview: "Overview"
            case .files: "Files"
            case .commits: "Commits"
            case .comments: "Comments"
            }
        }
    }

    let host: HostClient
    let url: URL
    /// Kept here, so it stays as the user left it while the page comes and goes.
    var segment: Segment

    private(set) var details: PullRequestDetails?
    private(set) var detailsError: String?
    /// Its changes as GitHub shows them, compared in its repository's
    /// checkout on the host.
    private(set) var files: [GitChangedFile] = []
    /// What the files' diffs are taken between, once they've loaded.
    private(set) var stage: GitDiffStage?
    private(set) var filesError: String?
    #if os(macOS)
    /// The files' diffs, read again whenever the files change.
    let diffs = FileDiffStackModel()
    #endif
    /// Whether a change is being made on GitHub.
    private(set) var isUpdating = false
    var actionError: String?
    /// Whether a merge deletes the branch on GitHub; the repository's own
    /// setting until it's changed.
    var deletesBranch = false
    /// Goes up with each refresh the user asks for, which fetches again.
    private(set) var refreshes = 0

    @ObservationIgnored private var tookBranchSetting = false
    @ObservationIgnored private var fetchedRefreshes = 0

    /// Opens on its files, or on its overview when its repository isn't
    /// checked out, since then its files can't be shown.
    init(host: HostClient, pullRequest: PullRequest) {
        self.host = host
        url = pullRequest.url
        segment = pullRequest.local == nil ? .overview : .files
    }

    func refresh() {
        refreshes += 1
    }

    /// Starts changing it on GitHub.
    func start(_ action: PullRequestAction) {
        Task { await perform(action) }
    }

    /// Reads it from GitHub, and its changes in the project `workspaceID`;
    /// the repository is fetched first after a refresh, else unless it was
    /// a few minutes ago.
    func load(_ pullRequest: PullRequest, workspaceID: UUID?) async {
        let fetching = refreshes != fetchedRefreshes
        fetchedRefreshes = refreshes
        async let read: Void = loadDetails()
        async let compared: Void = loadFiles(of: pullRequest, workspaceID: workspaceID, fetching: fetching)
        _ = await (read, compared)
    }

    /// Changes it on GitHub, taking how it is after when the host could
    /// read that; else the read its badge changing starts, or a refresh, catches up.
    private func perform(_ action: PullRequestAction) async {
        isUpdating = true
        defer { isUpdating = false }
        do {
            if case .pullRequest(let details) = try await host.request(.pullRequest(url: url, action: action)) {
                take(details)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func loadDetails() async {
        do {
            guard case .pullRequest(let details) = try await host.request(.pullRequest(url: url, action: .details)) else {
                throw HostClientError.unexpectedReply
            }
            take(details)
        } catch is CancellationError {
        } catch {
            detailsError = error.localizedDescription
        }
    }

    private func take(_ details: PullRequestDetails) {
        self.details = details
        detailsError = nil
        if !tookBranchSetting {
            tookBranchSetting = true
            deletesBranch = details.deletesBranchOnMerge
        }
    }

    /// What GitHub shows: its copies of both branches, however far the
    /// local ones are behind; the local branch only once the remote one is
    /// gone, as after merging. Offline, the remote's branches as last fetched.
    private func loadFiles(of pullRequest: PullRequest, workspaceID: UUID?, fetching: Bool) async {
        guard let workspaceID, let local = pullRequest.local else {
            files = []
            stage = nil
            filesError = "Its repository isn’t checked out on \(host.isLocal ? "this Mac" : host.name)."
            return
        }
        let root = local.repository
        let host = host
        func git(_ operation: GitOperation) async throws -> GitReply {
            try await host.git(operation, in: root, workspace: workspaceID)
        }
        do {
            _ = try? await git(fetching ? .fetch : .fetchIfStale)
            guard case .branches(let listing) = try await git(.branches) else {
                throw HostClientError.unexpectedReply
            }
            let base = pullRequest.base.map { "\(local.remote)/\($0)" }
            let remoteHead = "\(local.remote)/\(pullRequest.branch)"
            let head = listing.remoteBranches.contains { $0.name == remoteHead } ? remoteHead : pullRequest.branch
            guard case .comparison(let comparison) = try await git(.compare(base: base, head: head)) else {
                throw HostClientError.unexpectedReply
            }
            #if os(macOS)
            // The branch's name stays as its head moves, so its diffs are read again.
            if comparison.files != files { diffs.reload(root) }
            #endif
            files = comparison.files
            stage = .comparison(mergeBase: comparison.mergeBase, head: head)
            filesError = nil
        } catch is CancellationError {
        } catch {
            files = []
            stage = nil
            filesError = error.localizedDescription
        }
    }
}
