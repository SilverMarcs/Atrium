import SwiftMarkdownView
import SwiftUI

/// A change to a pull request that waits for the user's go-ahead.
enum PullRequestConfirmation {
    case merge(PullRequestMergeMethod)
    case close

    func title(for pullRequest: PullRequest) -> String {
        switch self {
        case .merge(let method): "\(method.title) \(pullRequest.numberText)?"
        case .close: "Close \(pullRequest.numberText) without merging?"
        }
    }

    func message(for pullRequest: PullRequest, deletesBranch: Bool) -> String {
        let base = pullRequest.base ?? "its base branch"
        switch self {
        case .merge(let method):
            let merge = switch method {
            case .squash: "Its commits go into \(base) as one commit."
            case .merge: "Its commits go into \(base) with a merge commit."
            case .fastForward: "Move \(base) to the latest commit without a merge commit."
            case .rebase: "Its commits go onto \(base) one by one."
            }
            return deletesBranch ? "\(merge) Its branch \(pullRequest.branch) is then deleted." : merge
        case .close:
            return "It can be reopened later."
        }
    }
}

// MARK: - Overview

/// How a pull request stands, what its author wrote about it, then its
/// checks one by one, after what `header` shows.
struct PullRequestOverview<Header: View>: View {
    let pullRequest: PullRequest
    let model: PullRequestPageModel
    @ViewBuilder var header: Header

    private var details: PullRequestDetails? { model.details }

    var body: some View {
        Form {
            header
            Section {
                LabeledContent("Repository") {
                    Text(pullRequest.repository)
                        .textSelection(.enabled)
                }
                LabeledContent("Branch") {
                    Text(pullRequest.base.map { "\(pullRequest.branch) → \($0)" } ?? pullRequest.branch)
                        .textSelection(.enabled)
                }
                if let details {
                    LabeledContent("Changes") {
                        let commits = "\(details.commits.count) \(details.commits.count == 1 ? "commit" : "commits")"
                        let files = "\(details.changedFiles) \(details.changedFiles == 1 ? "file" : "files")"
                        Text("\(commits) · \(files) · \(LineCounts.text(added: details.additions, removed: details.deletions))")
                            .monospacedDigit()
                    }
                }
            }
            Section {
                LabeledContent("Checks") { checksStatus }
                LabeledContent("Reviews") { reviewStatus }
                if pullRequest.isOpen {
                    LabeledContent("Merge") { mergeStatus }
                }
            }
            Section("Description") {
                description
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let checks = details?.checks, !checks.isEmpty {
                Section("Checks") {
                    ForEach(checks.sorted { $0.state.order < $1.state.order }, content: PullRequestCheckRow.init)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        #endif
    }

    /// What its author wrote about it, once it's read.
    @ViewBuilder
    private var description: some View {
        if let details {
            if details.body.isEmpty {
                Text("No description provided.")
                    .foregroundStyle(.secondary)
            } else {
                SwiftMarkdownView(details.body)
            }
        } else if let error = model.detailsError {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .lineLimit(3)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
        }
    }

    private var checksStatus: PullRequestStatusLabel {
        guard let checks = details?.checks else {
            return switch pullRequest.checks {
            case .passing: PullRequestStatusLabel("Passing", checks: .passed)
            case .failing: PullRequestStatusLabel("Failing", checks: .failed)
            case .pending: PullRequestStatusLabel("Pending", checks: .pending)
            case nil: PullRequestStatusLabel("None", checks: .skipped)
            }
        }
        let failed = checks.count { $0.state == .failed }
        let pending = checks.count { $0.state == .pending }
        let passed = checks.count { $0.state == .passed }
        if checks.isEmpty { return PullRequestStatusLabel("None", checks: .skipped) }
        if failed == 0, pending == 0 { return PullRequestStatusLabel("All passed", checks: .passed) }
        let counts = [(failed, "failing"), (pending, "pending"), (passed, "passed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        return PullRequestStatusLabel(counts, checks: failed > 0 ? .failed : .pending)
    }

    private var reviewStatus: PullRequestStatusLabel {
        let reviews = details?.reviews ?? []
        func by(_ state: PullRequestDetails.Review.State) -> String {
            let names = reviews.filter { $0.state == state }.map(\.author)
            return names.isEmpty ? "" : " by " + names.formatted()
        }
        return switch pullRequest.review {
        case .approved: PullRequestStatusLabel("Approved" + by(.approved), review: .approved)
        case .changesRequested: PullRequestStatusLabel("Changes requested" + by(.changesRequested), review: .changesRequested)
        case .reviewRequired: PullRequestStatusLabel("Review required", systemImage: "person.crop.circle.badge.questionmark", tint: .orange)
        case nil:
            reviews.isEmpty
                ? PullRequestStatusLabel("None", systemImage: "minus.circle", tint: .secondary)
                : PullRequestStatusLabel("Commented" + by(.commented), review: .commented)
        }
    }

    private var mergeStatus: PullRequestStatusLabel {
        let base = pullRequest.base ?? "its base"
        if pullRequest.state == .draft {
            return PullRequestStatusLabel("Draft, not ready to merge", systemImage: "pencil.circle", tint: .secondary)
        }
        return switch details?.mergeability {
        case .clean: PullRequestStatusLabel("Ready to merge", systemImage: "checkmark.circle.fill", tint: .green)
        case .conflicting: PullRequestStatusLabel("Conflicts with \(base)", systemImage: "xmark.circle.fill", tint: .red)
        case .behind: PullRequestStatusLabel("Behind \(base)", systemImage: "arrow.down.circle.fill", tint: .orange)
        case .blocked: PullRequestStatusLabel("Blocked by its requirements", systemImage: "lock.circle.fill", tint: .orange)
        case .unstable: PullRequestStatusLabel("Ready, with failing checks", systemImage: "exclamationmark.circle.fill", tint: .orange)
        case .unknown, nil: PullRequestStatusLabel("Checking…", systemImage: "circle.dotted", tint: .secondary)
        }
    }
}

// MARK: - Commits and comments

/// A pull request's commits, oldest first, once they're read.
struct PullRequestCommitsList: View {
    let pullRequest: PullRequest
    let model: PullRequestPageModel

    var body: some View {
        if let commits = model.details?.commits {
            if commits.isEmpty {
                ContentUnavailableView("No Commits", systemImage: "circle.dotted")
            } else {
                List(commits) { commit in
                    PullRequestCommitRow(commit: commit, pullRequest: pullRequest)
                        // No line above the first, under the page's picker.
                        .listRowSeparator(.hidden, edges: commit.id == commits.first?.id ? .top : [])
                }
                .listStyle(.plain)
                #if os(macOS)
                .scrollContentBackground(.hidden)
                #endif
            }
        } else if let error = model.detailsError {
            ContentUnavailableView("Commits Unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ProgressView()
        }
    }
}

/// What's been said on a pull request, oldest first, once it's read.
struct PullRequestCommentsList: View {
    let pullRequest: PullRequest
    let model: PullRequestPageModel

    var body: some View {
        if let comments = model.details?.comments {
            if comments.isEmpty {
                ContentUnavailableView("No Comments", systemImage: "text.bubble")
            } else {
                #if os(macOS)
                // Markdown bodies size themselves, which a lazy stack lets them do.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(comments) { comment in
                            PullRequestCommentRow(comment: comment, pullRequest: pullRequest)
                            Divider()
                        }
                    }
                }
                #else
                List(comments) { comment in
                    PullRequestCommentRow(comment: comment, pullRequest: pullRequest)
                        // The row pads itself, as the Mac's stack needs.
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden, edges: comment.id == comments.first?.id ? .top : [])
                }
                .listStyle(.plain)
                #endif
            }
        } else if let error = model.detailsError {
            ContentUnavailableView("Comments Unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ProgressView()
        }
    }
}

// MARK: - Rows

/// How one thing about a pull request stands, with a symbol in its color.
private struct PullRequestStatusLabel: View {
    let title: String
    let systemImage: String
    let tint: Color

    init(_ title: String, systemImage: String, tint: Color) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    /// How checks stand, in the symbol and color of a check in that state.
    init(_ title: String, checks state: PullRequestDetails.Check.State) {
        self.init(title, systemImage: state.systemImage, tint: state.tint)
    }

    /// How reviews stand, in the symbol and color of a review in that state.
    init(_ title: String, review state: PullRequestDetails.Review.State) {
        self.init(title, systemImage: state.systemImage, tint: state.tint)
    }

    var body: some View {
        #if os(iOS)
        // A Label here gives a form row a Label row's taller height.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(title)
                .lineLimit(2)
        }
        #else
        Label {
            Text(title)
                .lineLimit(2)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
        #endif
    }
}

/// One of a pull request's checks, linking to its results.
private struct PullRequestCheckRow: View {
    let check: PullRequestDetails.Check
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(check.name)
                    if let workflow = check.workflow {
                        Text(workflow)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: check.state.systemImage)
                    .foregroundStyle(check.state.tint)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let url = check.url {
                Button("Show Results", systemImage: "arrow.up.right.square") { openURL(url) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show Results")
            }
        }
    }
}

/// A commit of a pull request: its subject, then its short hash, author and when.
private struct PullRequestCommitRow: View {
    let commit: PullRequestDetails.Commit
    let pullRequest: PullRequest
    @Environment(\.openURL) private var openURL

    var body: some View {
        let details = [String(commit.hash.prefix(7)), commit.author, commit.date?.formatted(.relative(presentation: .named))]
            .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: 2) {
            Text(commit.subject)
                .lineLimit(2)
            Text(details)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .help(commit.hash)
        .contextMenu {
            Button("Copy Commit Hash", systemImage: "doc.on.doc") { Pasteboard.copy(commit.hash) }
            Button("Open on GitHub", systemImage: "arrow.up.right.square") {
                openURL.onGitHub(pullRequest.url.appending(path: "commits").appending(path: commit.hash))
            }
        }
    }
}

/// Something said on a pull request: who and when, what a review decided or
/// which line a comment is on, then what they wrote.
private struct PullRequestCommentRow: View {
    let comment: PullRequestDetails.Comment
    let pullRequest: PullRequest
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(comment.author)
                    .fontWeight(.semibold)
                if let review = comment.review {
                    Label(review.title, systemImage: review.systemImage)
                        .foregroundStyle(review.tint)
                }
                if let date = comment.date {
                    Text(date, format: .relative(presentation: .named))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .lineLimit(1)
            if let path = comment.path {
                Label(comment.line.map { "\(path):\($0)" } ?? path, systemImage: "doc.text")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if !comment.body.isEmpty {
                SwiftMarkdownView(comment.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .contextMenu {
            let url = comment.url ?? pullRequest.url
            Button("Copy Link", systemImage: "link") { Pasteboard.copy(url.absoluteString) }
            Button("Open on GitHub", systemImage: "arrow.up.right.square") { openURL.onGitHub(url) }
        }
    }
}

private extension OpenURLAction {
    /// Opens a page on GitHub: in the default browser on the Mac, rather than
    /// the chat's tab the view's action would send it to; on iOS as the app
    /// opens web pages.
    func onGitHub(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        callAsFunction(url)
        #endif
    }
}

// MARK: - States

private extension PullRequestDetails.Review.State {
    var title: String {
        switch self {
        case .approved: "approved"
        case .changesRequested: "requested changes"
        case .commented: "reviewed"
        }
    }

    var systemImage: String {
        switch self {
        case .approved: "checkmark.circle.fill"
        case .changesRequested: "exclamationmark.circle.fill"
        case .commented: "text.bubble"
        }
    }

    var tint: Color {
        switch self {
        case .approved: .green
        case .changesRequested: .red
        case .commented: .secondary
        }
    }
}

extension PullRequestMergeMethod {
    /// As GitHub names it on a pull request's merge button.
    var title: String {
        switch self {
        case .squash: "Squash and Merge"
        case .merge: "Create a Merge Commit"
        case .rebase: "Rebase and Merge"
        case .fastForward: "Fast-Forward Merge"
        }
    }
}

private extension PullRequestDetails.Check.State {
    /// Where its checks come in a list: failing first, skipped last.
    var order: Int {
        switch self {
        case .failed: 0
        case .pending: 1
        case .passed: 2
        case .skipped: 3
        }
    }

    var systemImage: String {
        switch self {
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .pending: "clock.fill"
        case .skipped: "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .passed: .green
        case .failed: .red
        case .pending: .orange
        case .skipped: .secondary
        }
    }
}
