import SwiftUI

/// A checkout's commits, newest first, each opening the files it changed.
struct CommitLogScreen: View {
    @State private var source: SourceControl
    let repository: URL
    @State private var entries: [GitLogEntry]?
    @State private var loadError: String?

    init(host: HostClient, workspaceID: UUID, repository: URL) {
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        self.repository = repository
    }

    var body: some View {
        List(entries ?? []) { entry in
            NavigationLink(value: Route.commit(source.workspace, repository: repository, hash: entry.hash, subject: entry.subject)) {
                CommitLogRow(entry: entry)
            }
            .contextMenu {
                Button("Copy Hash", systemImage: "number") { Pasteboard.copy(entry.hash) }
                Button("Copy Subject", systemImage: "doc.on.doc") { Pasteboard.copy(entry.subject) }
            }
        }
        .overlay {
            if let loadError {
                ContentUnavailableView("Can’t Load Commits", systemImage: "clock.arrow.circlepath", description: Text(loadError))
            } else if entries == nil {
                ProgressView()
                    .controlSize(.large)
            } else if entries?.isEmpty == true {
                ContentUnavailableView("No Commits", systemImage: "clock.arrow.circlepath", description: Text("No commits to show for this branch."))
            }
        }
        .navigationTitle("Branch Commits")
        .navigationSubtitle(subtitle)
        .toolbarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    /// The branch, and the repository when the project has several.
    private var subtitle: String {
        guard let status = source.repositories?.first(where: { $0.repositoryRootURL == repository }) else { return "" }
        return source.scope.folders.count > 1 ? "\(status.name) · \(status.shownBranch)" : status.shownBranch
    }

    private func load() async {
        do {
            entries = try await source.commitLog(at: repository)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// A commit: its subject over its short hash and age.
private struct CommitLogRow: View {
    let entry: GitLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.subject)
                .lineLimit(2)
            HStack(spacing: 6) {
                Text(entry.shortHash)
                    .monospaced()
                if let date = entry.date {
                    Text(date, format: .relative(presentation: .named))
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
