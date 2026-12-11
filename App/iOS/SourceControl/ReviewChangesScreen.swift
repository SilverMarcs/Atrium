import SwiftUI

/// A checkout's changes since its branch left its base, uncommitted ones
/// included, as a pull request would show them: each file opening its diff
/// from where the branch left. The base is the one asked for, else the base
/// of the branch's pull request, else the branch the host finds it most
/// likely left; the toolbar picks another while the page is open.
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
                            stage: .comparison(mergeBase: comparison.mergeBase, head: nil)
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
        return "vs \(comparison.base) · \(count) \(count == 1 ? "commit" : "commits")"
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
        // Asked on every load: the checkout may have switched branch.
        let base = base ?? status.flatMap { status in status.branchName.flatMap { source.host.pullRequestBase(of: $0, in: status) } }
        do {
            guard case .comparison(let compared) = try await source.git(.compare(base: base, head: nil), in: repository) else {
                throw HostClientError.unexpectedReply
            }
            comparison = compared
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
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
