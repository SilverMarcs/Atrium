import SwiftUI

/// What the Git tab lists, at its top: the working changes, which it can
/// commit, or a review of the branch since it left its base, of one of the
/// open chat's pull requests, or of a commit. A branch review also picks
/// what it's compared with.
struct GitScopeMenu: View {
    let state: GitInspectorState
    @Environment(AppModel.self) private var app

    private var snapshot: GitRepositoryStatus? { state.currentSnapshot }
    private var review: GitReview? { state.review }

    var body: some View {
        Menu {
            Group { items }
                // Mac menus leave out item icons unless asked for.
                .labelStyle(.titleAndIcon)
        } label: {
            label
                .lineLimit(1)
        }
        // As the footer's branch menu, which it pairs with.
        .controlSize(.large)
        .buttonSizing(.flexible)
    }

    @ViewBuilder
    private var items: some View {
        Picker("Show", selection: Binding(
            get: { review?.target },
            set: { target in
                if let target { state.showReview(target) } else { state.review = nil }
            }
        )) {
            Label("Working Changes", systemImage: "circle.dashed")
                .tag(GitReview.Target?.none)
            ForEach(branches, id: \.self) { target in
                Label(title(of: target), systemImage: "arrow.triangle.branch")
                    .tag(Optional(target))
            }
        }
        .pickerStyle(.inline)

        // Toggles rather than picker options, whose titles keep to one
        // line: a pull request's runs onto a second, as in the toolbar's menu.
        if !pullRequests.isEmpty {
            Section("Pull Requests") {
                ForEach(pullRequests) { item in
                    Toggle(isOn: shows(item.target)) {
                        Label(item.pullRequest.menuTitle, image: item.pullRequest.icon)
                    }
                }
            }
        }
        if !commits.isEmpty {
            Section("Commits") {
                ForEach(commits, id: \.self) { target in
                    Toggle(isOn: shows(target)) {
                        Label(title(of: target), systemImage: "circle.fill")
                    }
                }
            }
        }

        if let review {
            Divider()
            if case .branch = review.target.subject {
                baseMenu(review)
            }
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task {
                    await review.load(fetching: true)
                    await state.loadBranches(reloading: true)
                }
            }
            .disabled(review.isLoading)
        }
    }

    @ViewBuilder
    private var label: some View {
        if let pullRequest = review?.pullRequest {
            Label("\(pullRequest.numberText) \(pullRequest.title)", image: pullRequest.icon)
                .help("\(pullRequest.numberText) \(pullRequest.title)")
        } else if let review {
            let title = title(of: review.target)
            Label(title, systemImage: review.target.commitHash == nil ? "arrow.triangle.branch" : "circle.fill")
                .help(title)
        } else {
            Label("Working Changes", systemImage: "circle.dashed")
        }
    }

    // MARK: - Items

    private struct PullRequestItem: Identifiable {
        let pullRequest: PullRequest
        let target: GitReview.Target
        var id: URL { pullRequest.url }
    }

    /// The checkout's branch, then another branch or worktree under review.
    private var branches: [GitReview.Target] {
        guard let snapshot else { return [] }
        let checkout = GitReview.Target(subject: .branch(head: nil), repository: snapshot.repositoryRootURL)
        guard let shown = review?.target, case .branch = shown.subject, shown != checkout else { return [checkout] }
        return [checkout, shown]
    }

    /// The open chat's pull requests checked out on its host.
    private var pullRequests: [PullRequestItem] {
        guard let task = app.selectedTask?.task else { return [] }
        return task.pullRequests.compactMap { pullRequest in
            pullRequest.local.map {
                PullRequestItem(
                    pullRequest: pullRequest,
                    target: GitReview.Target(subject: .pullRequest(taskID: task.id, url: pullRequest.url), repository: $0.repository)
                )
            }
        }
    }

    /// The branch's unpushed commits, and the commit under review when it isn't one.
    private var commits: [GitReview.Target] {
        guard let snapshot else { return [] }
        var targets = snapshot.unpushedCommits.map {
            GitReview.Target(subject: .commit(hash: $0.hash, message: $0.message), repository: snapshot.repositoryRootURL)
        }
        if let shown = review?.target, let hash = shown.commitHash {
            if let index = targets.firstIndex(where: { $0.commitHash == hash }) {
                targets[index] = shown
            } else {
                targets.append(shown)
            }
        }
        return targets
    }

    /// "vs main" for the checkout, "feature vs main" for another
    /// branch or worktree, compared with the base they left, and a commit's
    /// short hash and message.
    private func title(of target: GitReview.Target) -> String {
        switch target.subject {
        case .branch(let head):
            // The base is the host's guess until compared, so only the shown one's.
            let base = review?.target == target ? review?.comparison?.base : nil
            // The checkout's branch shows in the footer below.
            if head == nil, target.repository == snapshot?.repositoryRootURL {
                return base.map { "vs \($0)" } ?? "Branch"
            }
            let name = head ?? target.repository.lastPathComponent
            return base.map { "\(name) vs \($0)" } ?? name
        case .pullRequest(_, let url):
            return url.lastPathComponent
        case .commit(let hash, let message):
            // Menus don't truncate on their own.
            return "\(hash.prefix(7)) \(message.count > 40 ? String(message.prefix(40)) + "…" : message)"
        }
    }

    /// The branches a branch review can be compared with.
    private func baseMenu(_ review: GitReview) -> some View {
        let current = review.comparison?.base ?? state.branches?.mergeTarget ?? ""
        let local = state.branches?.branches.filter { !$0.isRemote }.map(\.name) ?? []
        let remote = state.branches?.remoteBranches.map(\.name) ?? []
        return Menu("Compare With", systemImage: "arrow.left.arrow.right") {
            Picker("Compare With", selection: Binding(
                get: { current },
                set: { base in Task { await state.compare(review, with: base) } }
            )) {
                if !local.contains(current) && !remote.contains(current) {
                    Text(current).tag(current)
                }
                Section("Local") {
                    ForEach(local, id: \.self) { Text($0).tag($0) }
                }
                Section("Remote") {
                    ForEach(remote, id: \.self) { Text($0).tag($0) }
                }
            }
            .pickerStyle(.inline)
            // The submenu already says what it picks.
            .labelsHidden()
        }
        .disabled(review.isLoading)
    }

    /// Checked while the list shows a target; checking it shows that one.
    private func shows(_ target: GitReview.Target) -> Binding<Bool> {
        Binding {
            review?.target == target
        } set: { isOn in
            if isOn { state.showReview(target) }
        }
    }
}

private extension GitReview.Target {
    var commitHash: String? {
        if case .commit(let hash, _) = subject { hash } else { nil }
    }
}
