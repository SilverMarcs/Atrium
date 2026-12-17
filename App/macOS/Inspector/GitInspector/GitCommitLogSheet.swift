import AppKit
import SwiftUI

/// A repository's commits, newest first; picking one shows its changes in the Changes tab.
struct GitCommitLogSheet: View {
    let state: GitInspectorState
    let repository: GitRepositoryStatus
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [GitLogEntry] = []
    @State private var isLoading = true
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let loadError {
                    ContentUnavailableView("Can’t Load Commits", systemImage: "clock.arrow.circlepath", description: Text(loadError))
                } else if entries.isEmpty {
                    ContentUnavailableView(
                        "No Commits",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("No commits to show for this branch.")
                    )
                } else {
                    List(entries) { entry in
                        commitRow(entry)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { openDiffs(for: entry) }
                            .listRowSeparator(.visible)
                    }
                    .listStyle(.inset)
                }
            }
            .navigationTitle("Branch Commits")
            .navigationSubtitle(repository.shownBranch)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(width: 520, height: 480)
        .task {
            await load()
        }
    }

    private func openDiffs(for entry: GitLogEntry) {
        state.show(.commit(entry.hash, message: entry.subject, in: repository.repositoryRootURL))
        dismiss()
    }

    @ViewBuilder
    private func commitRow(_ entry: GitLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.subject)
                .font(.body)
                .lineLimit(2)
            HStack(spacing: 6) {
                Text(entry.shortHash)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let date = entry.date {
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Copy Hash") {
                copyToClipboard(entry.hash)
            }
            Button("Copy Short Hash") {
                copyToClipboard(entry.shortHash)
            }
            Button("Copy Subject") {
                copyToClipboard(entry.subject)
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await state.model.commitLog(at: repository.repositoryRootURL)
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func copyToClipboard(_ string: String) {
        Pasteboard.copy(string)
    }
}
