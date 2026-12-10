import SwiftMarkdownView
import SwiftUI

/// One of the chat's pull requests, in the Pull Requests tab: its header
/// with its actions, then its overview (how it stands and its description),
/// its files' diffs (shown first), its commits or its comments.
struct PullRequestPage: View {
    let pullRequest: PullRequest
    /// What the page reads from GitHub and changes there.
    @Bindable var model: PullRequestPageModel
    let project: Project?
    @State private var confirming: Confirmation?
    /// Whether the files are wide enough for diffs side by side.
    @State private var fitsSideBySide = false
    @AppStorage(DiffLayout.key) private var preferredLayout = DiffLayout.standard

    /// A change that waits for the user's go-ahead.
    private enum Confirmation {
        case merge(PullRequestMergeMethod)
        case close
    }

    /// Reads it again when the chat's badge for it changes, or a refresh is asked for.
    private struct LoadKey: Hashable {
        var pullRequest: PullRequest
        var refreshes: Int
    }

    private var details: PullRequestDetails? { model.details }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                Picker("Show", selection: $model.segment) {
                    Text("Overview").tag(PullRequestPageModel.Segment.overview)
                    Text("Files").tag(PullRequestPageModel.Segment.files)
                    Text("Commits").tag(PullRequestPageModel.Segment.commits)
                    Text("Comments").tag(PullRequestPageModel.Segment.comments)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity)
            }
            .padding(16)
            Divider()
            Group {
                switch model.segment {
                case .overview: overview
                case .files: files
                case .commits: commits
                case .comments: comments
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: LoadKey(pullRequest: pullRequest, refreshes: model.refreshes)) {
            await model.load(pullRequest, in: project)
        }
        .confirmationDialog(confirmationTitle, isPresented: $confirming.isPresent(), presenting: confirming) { confirmation in
            switch confirmation {
            case .merge(let method):
                Button(method.title) { model.start(.merge(method, deleteBranch: model.deletesBranch)) }
            case .close:
                Button("Close Pull Request", role: .destructive) { model.start(.close) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(confirmationMessage(confirmation))
        }
        .alert("Couldn’t Update \(pullRequest.numberText)", isPresented: $model.actionError.isPresent()) {
            Button("OK") {}
        } message: {
            Text(model.actionError ?? "")
        }
    }

    // MARK: - Header

    /// Its state, number and title, then its actions, all in one row when
    /// the whole title fits there, otherwise the title on its own lines.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                stateLabel
                title
                    .lineLimit(1)
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    stateLabel
                    Spacer(minLength: 8)
                    actions
                }
                .padding(.bottom, 4)
                title
                    .lineLimit(3)
            }
        }
    }

    private var stateLabel: some View {
        Label {
            Text(pullRequest.stateName)
        } icon: {
            Image(pullRequest.icon)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(pullRequest.tint)
        .fixedSize()
    }

    private var title: some View {
        Text(pullRequest.numberText + " " + pullRequest.title)
            .font(.title3.weight(.semibold))
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var actions: some View {
        // Its room is always kept, so its showing doesn't change which header fits.
        ZStack {
            if model.isUpdating {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 16)
        primaryAction
            .disabled(model.isUpdating)
    }

    /// What comes next for it: marking a draft ready, merging it while it's
    /// open, or reopening it once it's closed.
    @ViewBuilder
    private var primaryAction: some View {
        switch pullRequest.state {
        case .draft:
            splitButton("Ready for Review") { model.start(.markReady) } menu: { otherActions }
        case .open:
            let methods = details?.mergeMethods ?? []
            let isConflicting = details?.mergeability == .conflicting
            // Only merging waits on its details and conflicts; the rest
            // under the arrow stays available.
            splitButton(methods.first?.title ?? "Merge") {
                if let method = methods.first, !isConflicting { confirming = .merge(method) }
            } menu: {
                ForEach(methods, id: \.self) { method in
                    Button(method.title) { confirming = .merge(method) }
                        .disabled(isConflicting)
                }
                Toggle("Delete Branch After Merging", isOn: $model.deletesBranch)
                Divider()
                otherActions
            }
            .help(isConflicting ? "Resolve its conflicts first" : methods.first?.title ?? "Merge")
        case .closed:
            splitButton("Reopen") { model.start(.reopen) } menu: { otherActions }
        case .merged:
            EmptyView()
        }
    }

    /// One button for the next step, its arrow opening the rest, as a split button.
    private func splitButton<Items: View>(_ title: String, action: @escaping () -> Void,
                                          @ViewBuilder menu: () -> Items) -> some View {
        Menu {
            menu()
                // Mac menus leave out item icons unless asked for.
                .labelStyle(.titleAndIcon)
        } label: {
            Text(title)
        } primaryAction: {
            action()
        }
        .menuStyle(.button)
        .buttonStyle(.borderedProminent)
        .fixedSize()
    }

    /// What else can be done with it, under the primary action's arrow.
    @ViewBuilder
    private var otherActions: some View {
        if pullRequest.state == .open {
            Button("Convert to Draft", systemImage: "pencil") { model.start(.convertToDraft) }
        }
        if pullRequest.isOpen {
            Button("Close Pull Request…", systemImage: "xmark.circle") { confirming = .close }
        }
        Button("Copy Link", systemImage: "link") { Pasteboard.copy(pullRequest.url.absoluteString) }
    }

    // MARK: - Overview

    /// How it stands, what its author wrote about it, then its checks one by one.
    private var overview: some View {
        Form {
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
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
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

    private var checksStatus: StatusLabel {
        guard let checks = details?.checks else {
            return switch pullRequest.checks {
            case .passing: StatusLabel("Passing", checks: .passed)
            case .failing: StatusLabel("Failing", checks: .failed)
            case .pending: StatusLabel("Pending", checks: .pending)
            case nil: StatusLabel("None", checks: .skipped)
            }
        }
        let failed = checks.count { $0.state == .failed }
        let pending = checks.count { $0.state == .pending }
        let passed = checks.count { $0.state == .passed }
        if checks.isEmpty { return StatusLabel("None", checks: .skipped) }
        if failed == 0, pending == 0 { return StatusLabel("All passed", checks: .passed) }
        let counts = [(failed, "failing"), (pending, "pending"), (passed, "passed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
        return StatusLabel(counts, checks: failed > 0 ? .failed : .pending)
    }

    private var reviewStatus: StatusLabel {
        let reviews = details?.reviews ?? []
        func by(_ state: PullRequestDetails.Review.State) -> String {
            let names = reviews.filter { $0.state == state }.map(\.author)
            return names.isEmpty ? "" : " by " + names.formatted()
        }
        return switch pullRequest.review {
        case .approved: StatusLabel("Approved" + by(.approved), review: .approved)
        case .changesRequested: StatusLabel("Changes requested" + by(.changesRequested), review: .changesRequested)
        case .required: StatusLabel("Review required", systemImage: "person.crop.circle.badge.questionmark", tint: .orange)
        case nil:
            reviews.isEmpty
                ? StatusLabel("None", systemImage: "minus.circle", tint: .secondary)
                : StatusLabel("Commented" + by(.commented), review: .commented)
        }
    }

    private var mergeStatus: StatusLabel {
        let base = pullRequest.base ?? "its base"
        if pullRequest.state == .draft {
            return StatusLabel("Draft, not ready to merge", systemImage: "pencil.circle", tint: .secondary)
        }
        return switch details?.mergeability {
        case .clean: StatusLabel("Ready to merge", systemImage: "checkmark.circle.fill", tint: .green)
        case .conflicting: StatusLabel("Conflicts with \(base)", systemImage: "xmark.circle.fill", tint: .red)
        case .behind: StatusLabel("Behind \(base)", systemImage: "arrow.down.circle.fill", tint: .orange)
        case .blocked: StatusLabel("Blocked by its requirements", systemImage: "lock.circle.fill", tint: .orange)
        case .unstable: StatusLabel("Ready, with failing checks", systemImage: "exclamationmark.circle.fill", tint: .orange)
        case .unknown, nil: StatusLabel("Checking…", systemImage: "circle.dotted", tint: .secondary)
        }
    }

    // MARK: - Files and commits

    @ViewBuilder
    private var files: some View {
        if let stage = model.stage, let repository = pullRequest.local?.repository, let project {
            if model.files.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "doc.richtext")
            } else {
                List {
                    FileDiffSections(
                        project: project,
                        files: model.files.map { FileDiffItem($0.file, in: repository, stage: stage, added: $0.added, removed: $0.removed) },
                        status: nil,
                        model: model.diffs,
                        layout: preferredLayout.fitting(sideBySide: fitsSideBySide)
                    )
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Just whether it fits, so resizing doesn't redraw every file.
                .onGeometryChange(for: Bool.self) { $0.size.width >= DiffLayout.sideBySideWidth } action: { fitsSideBySide = $0 }
            }
        } else if let error = model.filesError {
            ContentUnavailableView("Files Unavailable", systemImage: "doc.questionmark", description: Text(error))
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private var commits: some View {
        if let commits = details?.commits {
            if commits.isEmpty {
                ContentUnavailableView("No Commits", systemImage: "circle.dotted")
            } else {
                List(commits) { commit in
                    PullRequestCommitRow(commit: commit, pullRequest: pullRequest)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        } else if let error = model.detailsError {
            ContentUnavailableView("Commits Unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private var comments: some View {
        if let comments = details?.comments {
            if comments.isEmpty {
                ContentUnavailableView("No Comments", systemImage: "text.bubble")
            } else {
                // Markdown bodies size themselves, which a lazy stack lets them do.
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(comments) { comment in
                            PullRequestCommentRow(comment: comment, pullRequest: pullRequest)
                            Divider()
                        }
                    }
                }
            }
        } else if let error = model.detailsError {
            ContentUnavailableView("Comments Unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
        } else {
            ProgressView()
        }
    }

    // MARK: - Confirmation

    private var confirmationTitle: String {
        switch confirming {
        case .merge(let method): "\(method.title) \(pullRequest.numberText)?"
        case .close: "Close \(pullRequest.numberText) without merging?"
        case nil: ""
        }
    }

    private func confirmationMessage(_ confirmation: Confirmation) -> String {
        let base = pullRequest.base ?? "its base branch"
        switch confirmation {
        case .merge(let method):
            let merge = switch method {
            case .squash: "Its commits go into \(base) as one commit."
            case .merge: "Its commits go into \(base) with a merge commit."
            case .rebase: "Its commits go onto \(base) one by one."
            }
            return model.deletesBranch ? "\(merge) Its branch \(pullRequest.branch) is then deleted on GitHub." : merge
        case .close:
            return "It can be reopened later."
        }
    }
}

/// How one thing about a pull request stands, with a symbol in its color.
private struct StatusLabel: View {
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
        Label {
            Text(title)
                .lineLimit(2)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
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
                NSWorkspace.shared.open(pullRequest.url.appending(path: "commits").appending(path: commit.hash))
            }
        }
    }
}

/// Something said on a pull request: who and when, what a review decided or
/// which line a comment is on, then what they wrote.
private struct PullRequestCommentRow: View {
    let comment: PullRequestDetails.Comment
    let pullRequest: PullRequest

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
            Button("Open on GitHub", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(url) }
        }
    }
}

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
