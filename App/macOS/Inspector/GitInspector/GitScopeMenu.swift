import SwiftUI

/// What the Changes tab shows of every repository, in its toolbar: the
/// uncommitted changes, each branch against its base, or a commit. A branch
/// review also picks what each repository is compared with.
struct GitScopeMenu: View {
    let state: GitInspectorState
    /// Names the scope beside its symbol; just the symbol where room is short.
    var showsTitle = true

    private var scope: ChangesScope { state.scope }
    private var repositories: [GitRepositoryStatus] { state.model.repositories ?? [] }

    var body: some View {
        Menu {
            Group { items }
                // Mac menus leave out item icons unless asked for.
                .labelStyle(.titleAndIcon)
        } label: {
            let label = Label(title(of: scope), systemImage: systemImage(of: scope)).lineLimit(1)
            if showsTitle {
                label.labelStyle(.titleAndIcon)
            } else {
                label.labelStyle(.iconOnly)
            }
        }
        .help(title(of: scope))
    }

    @ViewBuilder
    private var items: some View {
        Picker("Show", selection: Binding(get: { scope }, set: { state.show($0) })) {
            ForEach(scopes, id: \.self) { scope in
                Label(title(of: scope), systemImage: systemImage(of: scope))
                    .tag(scope)
            }
        }
        .pickerStyle(.inline)

        // Toggles rather than picker options, whose titles keep to one line.
        if !commits.isEmpty {
            Section("Commits") {
                ForEach(commits, id: \.self) { commit in
                    Toggle(isOn: Binding(get: { scope == commit }, set: { if $0 { state.show(commit) } })) {
                        Label(title(of: commit), systemImage: "circle.fill")
                    }
                }
            }
        }

        if !comparedReviews.isEmpty {
            Divider()
            ForEach(comparedReviews, id: \.target) { review in
                baseMenu(review)
            }
        }
    }

    // MARK: - Items

    /// Every repository's uncommitted changes and branch, then one
    /// repository's other branch while it's shown.
    private var scopes: [ChangesScope] {
        if case .review(let target) = scope, case .branch = target.subject { [.uncommitted, .branches, scope] } else { [.uncommitted, .branches] }
    }

    /// Each repository's unpushed commits, and the commit shown when it isn't one.
    private var commits: [ChangesScope] {
        var commits = repositories.flatMap { status in
            status.unpushedCommits.map {
                ChangesScope.review(GitReview.Target(subject: .commit(hash: $0.hash, message: $0.message), repository: status.repositoryRootURL))
            }
        }
        if case .review(let target) = scope, case .commit = target.subject, !commits.contains(scope) {
            commits.append(scope)
        }
        return commits
    }

    /// The branch reviews shown, each picking what it's compared with.
    private var comparedReviews: [GitReview] {
        state.reviews.values
            .filter { if case .branch = $0.target.subject { true } else { false } }
            .sorted { $0.target.repository.filePath < $1.target.repository.filePath }
    }

    private func title(of scope: ChangesScope) -> String {
        switch scope {
        case .uncommitted:
            return "Uncommitted"
        case .branches:
            // The base once compared, when every repository's is the same.
            let bases = Set(comparedReviews.compactMap(\.comparison?.base))
            return bases.count == 1 ? "Branch vs \(bases.first!)" : "Branch vs Base"
        case .review(let target):
            switch target.subject {
            case .branch(let head):
                let name = head ?? target.repository.lastPathComponent
                let base = comparedReviews.first?.comparison?.base
                return base.map { "\(name) vs \($0)" } ?? name
            case .commit(let hash, let message):
                // Menus don't truncate on their own.
                let message = message.count > 40 ? String(message.prefix(40)) + "…" : message
                let commit = "\(hash.prefix(7)) \(message)"
                return repositories.count > 1 ? "\(repositoryName(target.repository)) · \(commit)" : commit
            }
        }
    }

    private func systemImage(of scope: ChangesScope) -> String {
        switch scope {
        case .uncommitted: "circle.dashed"
        case .branches: "arrow.triangle.branch"
        case .review(let target):
            if case .commit = target.subject { "circle.fill" } else { "arrow.triangle.branch" }
        }
    }

    private func repositoryName(_ checkout: URL) -> String {
        repositories.first { $0.contains(checkout) }?.name ?? checkout.lastPathComponent
    }

    /// The branches a branch review can be compared with.
    private func baseMenu(_ review: GitReview) -> some View {
        let listing = state.branchListings[review.target.repository]
        let current = review.comparison?.base ?? listing?.mergeTarget ?? ""
        let local = listing?.branches.filter { !$0.isRemote }.map(\.name) ?? []
        let remote = listing?.remoteBranches.map(\.name) ?? []
        let title = comparedReviews.count > 1 ? "Compare \(repositoryName(review.target.repository)) With" : "Compare With"
        return Menu(title, systemImage: "arrow.left.arrow.right") {
            Picker(title, selection: Binding(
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
}
