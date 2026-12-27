import SwiftUI

/// Finds lines in a project's files on its host, up to its caps, below what
/// the project's scope shows.
struct SearchScreen: View {
    let host: HostClient
    let workspaceID: UUID
    @State private var query = ""
    @State private var results: [FileSearchResult]?
    @State private var isTruncated = false
    @State private var isSearching = false
    @State private var error: String?
    @State private var searchTask: Task<Void, Never>?

    private var workspace: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }
    private var scope: ProjectScope { host.scope(for: workspaceID) }

    var body: some View {
        List {
            if isTruncated {
                Text("Showing the first matches only. Search for something more specific to see the rest.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(results ?? []) { result in
                Section {
                    ForEach(result.matches) { match in
                        NavigationLink(value: Route.file(workspace, path: result.path, line: match.lineNumber)) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(match.lineNumber, format: .number.grouping(.never))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.tertiary)
                                Text(match.line.trimmingCharacters(in: .whitespaces))
                                    .font(.footnote.monospaced())
                                    .lineLimit(2)
                            }
                        }
                    }
                } header: {
                    Text(result.relativePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .overlay {
            if isSearching {
                ProgressView()
                    .controlSize(.large)
            } else if let error {
                ContentUnavailableView("Couldn’t Search", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if results?.isEmpty == true {
                ContentUnavailableView.search(text: query)
            } else if results == nil {
                ContentUnavailableView("Search in Files", systemImage: "magnifyingglass", description: Text("Find text in \(folderName)’s files."))
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Text to find")
        .onSubmit(of: .search) {
            startSearch()
        }
        .projectScopeTitle(host: host, workspaceID: workspaceID, placeholder: "Search")
        // Searching again below the folder now shown, so no result points into another checkout.
        .onChange(of: scope.filesRoot) {
            if results != nil { startSearch() }
        }
    }

    private var folderName: String {
        scope.selected?.name ?? host.workspace(workspaceID)?.name ?? "this project"
    }

    /// Replaces any search still running, so an older reply can't overwrite a newer one.
    private func startSearch() {
        searchTask?.cancel()
        searchTask = Task { await search() }
    }

    private func search() async {
        guard !query.isEmpty else {
            isSearching = false
            return
        }
        let root = scope.filesRoot.filePath
        isSearching = true
        error = nil
        do {
            guard case .matches(let results, let isTruncated) = try await host.files(.search(root: root, query: query), in: workspaceID) else {
                throw HostClientError.unexpectedReply
            }
            guard !Task.isCancelled else { return }
            self.results = results
            self.isTruncated = isTruncated
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        isSearching = false
    }
}
