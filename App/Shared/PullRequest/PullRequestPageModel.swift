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
    /// T3 reads the linked PR directly, even when the host has no local branch.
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
    /// Ask T3 to delete the source branch after a successful merge.
    var deletesBranch = false
    /// Goes up with each refresh the user asks for, which fetches again.
    private(set) var refreshes = 0

    init(host: HostClient, pullRequest: PullRequest) {
        self.host = host
        url = pullRequest.url
        segment = .files
    }

    func refresh() {
        refreshes += 1
    }

    /// Starts changing it on GitHub.
    func start(_ action: PullRequestAction) {
        Task { await perform(action) }
    }

    func load() async {
        async let read: Void = loadDetails()
        async let patches: Void = loadFiles()
        _ = await (read, patches)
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
        if !details.canDeleteBranch { deletesBranch = false }
    }

    private func loadFiles() async {
        do {
            guard case .git(.files(let updated)) = try await host.request(.pullRequest(url: url, action: .files)) else {
                throw HostClientError.unexpectedReply
            }
            try Task.checkCancellation()
            #if os(macOS)
            // Another push can change the patch without changing its line counts.
            diffs.reload(url)
            #endif
            files = updated
            stage = .pullRequest(url: url)
            filesError = nil
        } catch is CancellationError {
        } catch {
            files = []
            stage = nil
            filesError = error.localizedDescription
        }
    }
}
