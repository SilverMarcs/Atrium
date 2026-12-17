import SwiftUI

/// Compares the checkout and its working changes with the selected base.
/// T3 picks the default when no branch is specified.
struct ReviewChangesScreen: View {
    @State private var source: SourceControl
    let repository: URL
    /// The base picked, or nil to find one.
    @State private var base: String?
    @State private var comparison: GitComparison?
    @State private var listing: GitBranchListing?
    @State private var loadError: String?

    init(host: HostClient, workspaceID: UUID, repository: URL, base: String?) {
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        self.repository = repository
        _base = State(initialValue: base)
    }

    private var status: GitRepositoryStatus? {
        source.repositories?.first { $0.repositoryRootURL == repository }
    }

    var body: some View {
        List {
            if let comparison, !comparison.files.isEmpty {
                Section {
                    ForEach(comparison.files) { file in
                        NavigationLink(value: Route.fileDiff(
                            source.workspace, file: file, repository: repository,
                            stage: .comparison(mergeBase: comparison.mergeBase, base: comparison.base)
                        )) {
                            ChangedFileLabel(file: file)
                        }
                    }
                } header: {
                    ChangedFilesHeader(fileCount: comparison.files.count, lines: GitLineCounts(added: comparison.added, removed: comparison.removed))
                }
            }
        }
        .overlay {
            if let loadError {
                ContentUnavailableView("Can’t Compare", systemImage: "arrow.triangle.pull", description: Text(loadError))
            } else if let comparison, comparison.files.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "checkmark.circle", description: Text("Nothing has changed since \(comparison.base)."))
            } else if comparison == nil {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .navigationTitle(status?.shownBranch ?? repository.lastPathComponent)
        .navigationSubtitle(subtitle)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                baseMenu
            }
        }
        // The page it was opened from stops following the status once covered.
        .task(id: source.scope.gitScope) { await source.host.follow(.git(source.scope.gitScope)) }
        // Again as the working tree changes, since it's compared too.
        .task(id: Trigger(status: status, base: base)) { await load() }
        .refreshable { await load() }
    }

    /// "vs main · 3 commits".
    private var subtitle: String {
        guard let comparison else { return "" }
        let count = comparison.commitCount
        let suffix = comparison.historyTruncated ? "+" : ""
        return "vs \(comparison.base) · \(count)\(suffix) \(count == 1 ? "commit" : "commits")"
    }

    /// The branches to compare with, local then remote.
    private var baseMenu: some View {
        let current = comparison?.base ?? base ?? ""
        let local = listing?.branches.filter { !$0.isRemote }.map(\.name) ?? []
        let remote = listing?.remoteBranches.map(\.name) ?? []
        return Menu {
            Picker("Compare With", selection: Binding(get: { current }, set: { base = $0 })) {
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
        } label: {
            Label("Compare With", systemImage: "arrow.left.arrow.right")
        }
        .disabled(listing == nil)
    }

    private func load() async {
        do {
            guard case .comparison(let compared) = try await source.git(.compare(base: base), in: repository) else {
                throw HostClientError.unexpectedReply
            }
            try Task.checkCancellation()
            comparison = compared
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            comparison = nil
            loadError = error.localizedDescription
        }
        if listing == nil, case .branches(let branches) = try? await source.git(.branches, in: repository) {
            listing = branches
        }
    }

    private struct Trigger: Equatable {
        let status: GitRepositoryStatus?
        let base: String?
    }
}
