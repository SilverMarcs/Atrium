import SwiftUI

/// The files one commit changed, each opening its diff in that commit, under
/// the commit's subject.
struct CommitFilesScreen: View {
    @State private var source: SourceControl
    let repository: URL
    let hash: String
    let subject: String
    @State private var files: [GitChangedFile]?
    @State private var loadError: String?

    init(host: HostClient, workspaceID: UUID, repository: URL, hash: String, subject: String) {
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        self.repository = repository
        self.hash = hash
        self.subject = subject
    }

    var body: some View {
        List {
            Section {
                Text(subject)
                    .textSelection(.enabled)
            }
            if let files, !files.isEmpty {
                Section {
                    ForEach(files) { file in
                        NavigationLink(value: Route.fileDiff(source.workspace, file: file, repository: repository, stage: .commit(hash: hash))) {
                            ChangedFileLabel(file: file)
                        }
                    }
                } header: {
                    ChangedFilesHeader(fileCount: files.count, lines: files.lineTotal)
                }
            }
        }
        .contentMargins(.top, 10)
        .overlay {
            if let loadError {
                ContentUnavailableView("No Files", systemImage: "doc", description: Text(loadError))
            } else if files == nil {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .navigationTitle(String(hash.prefix(7)))
        .toolbarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        do {
            guard case .files(let changed) = try await source.git(.commitFiles(hash: hash), in: repository) else {
                throw HostClientError.unexpectedReply
            }
            files = changed
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// How many files a list holds, with what they add and remove in all.
struct ChangedFilesHeader: View {
    let fileCount: Int
    let lines: GitLineCounts?

    var body: some View {
        HStack {
            Text("\(fileCount) \(fileCount == 1 ? "File" : "Files")")
            Spacer()
            if let lines {
                LineCounts(added: lines.added, removed: lines.removed)
            }
        }
    }
}

extension [GitChangedFile] {
    /// What the files add and remove together, nil when no file was counted.
    var lineTotal: GitLineCounts? {
        let counted = compactMap(\.lines)
        guard !counted.isEmpty else { return nil }
        return GitLineCounts(added: counted.reduce(0) { $0 + $1.added }, removed: counted.reduce(0) { $0 + $1.removed })
    }
}
