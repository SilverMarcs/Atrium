import SwiftUI

/// What the Changes tab shows of every repository, in its toolbar: the
/// uncommitted changes, each branch against its base, or a commit. A branch
/// review also picks what each repository is compared with.
struct GitScopeMenu: View {
    let state: GitInspectorState
    /// Names the scope beside its symbol; just the symbol where room is short.
    var showsTitle = true

    private var scope: ChangesScope { state.scope }
    private var repositories: [GitRepositoryStatus] { state.listedRepositories }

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

        if !comparedReviews.isEmpty {
            Divider()
            ForEach(comparedReviews, id: \.target) { review in
                baseMenu(review)
            }
        }
    }

    // MARK: - Items

    private var scopes: [ChangesScope] {
        if case .commit = scope { [.uncommitted, .branches, scope] } else { [.uncommitted, .branches] }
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
        case .commit(let hash, let message, let repository):
            let message = message.count > 40 ? String(message.prefix(40)) + "…" : message
            let commit = "\(hash.prefix(7)) \(message)"
            return repositories.count > 1 ? "\(repositoryName(repository)) · \(commit)" : commit
        }
    }

    private func systemImage(of scope: ChangesScope) -> String {
        switch scope {
        case .uncommitted: "circle.dashed"
        case .branches: "arrow.triangle.branch"
        case .commit: "circle.fill"
        }
    }

    private func repositoryName(_ checkout: URL) -> String {
        repositories.first { $0.contains(checkout) }?.name ?? checkout.lastPathComponent
    }

    /// The branches a branch review can be compared with.
    private func baseMenu(_ review: GitReview) -> some View {
        let listing = state.branchListings[review.target.repository]
        let current = review.comparison?.base ?? state.base(of: review.target) ?? ""
        let local = listing?.branches.filter { !$0.isRemote }.map(\.name) ?? []
        let remote = listing?.remoteBranches.map(\.name) ?? []
        let title = comparedReviews.count > 1 ? "Compare \(repositoryName(review.target.repository)) With" : "Compare With"
        return Menu(title, systemImage: "arrow.left.arrow.right") {
            Picker(title, selection: Binding(
                get: { current },
                set: { base in Task { await state.compare(review, with: base) } }
            )) {
                if !current.isEmpty && !local.contains(current) && !remote.contains(current) {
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
