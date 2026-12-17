import SwiftUI

/// One changed file's diff.
struct FileDiffScreen: View {
    let file: GitChangedFile
    @State private var source: SourceControl
    @State private var loader = DiffLoadModel()
    /// The loaded hunks, kept so their highlighting survives redraws.
    @State private var hunks: [FileDiffHunk] = []
    /// Whether a diff too big to draw unasked was asked for.
    @State private var isRevealed = false
    /// The app's one diff layout, which the toolbar switches as Settings does.
    @AppStorage(DiffLayout.key) private var layout = DiffLayout.standard
    private let reference: GitDiffReference

    init(host: HostClient, workspaceID: UUID, file: GitChangedFile, repository: URL, stage: GitDiffStage) {
        self.file = file
        _source = State(initialValue: SourceControl(host: host, workspaceID: workspaceID))
        reference = GitDiffReference(
            repositoryRootURL: repository,
            fileURL: file.fileURL,
            repositoryRelativePath: file.repositoryRelativePath,
            stage: stage,
            kind: file.kind,
            previousPath: file.previousPath
        )
    }

    var body: some View {
        Group {
            switch loader.phase {
            case .loading:
                ProgressView()
            case .text(_, let foldReason, _):
                if hunks.isEmpty {
                    ContentUnavailableView("No Changes", systemImage: "doc.plaintext")
                } else if let foldReason, !isRevealed {
                    ContentUnavailableView {
                        Label(foldReason, systemImage: "doc.plaintext")
                    } actions: {
                        Button("Show Diff") { isRevealed = true }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(hunks) { DiffHunkView(hunk: $0, layout: layout) }
                        }
                        .padding(.vertical, 8)
                    }
                }
            case .message(let message):
                ContentUnavailableView("No Diff", systemImage: "doc.plaintext", description: Text(message))
            }
        }
        .navigationTitle(file.name)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if !FileTypes.isImage(file.fileURL.path) {
                ToolbarItem(placement: .primaryAction) {
                    Toggle("Side by Side", systemImage: "rectangle.split.2x1", isOn: Binding(
                        get: { layout == .sideBySide },
                        set: { layout = $0 ? .sideBySide : .unified }
                    ))
                }
            }
            if !isPullRequest {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: Route.file(source.workspace, path: file.fileURL.path(percentEncoded: false))) {
                        Label("Open File", systemImage: "arrow.up.forward.square")
                    }
                }
            }
        }
        .task(id: file) { await load() }
        .refreshable { await load() }
    }

    private var isPullRequest: Bool {
        if case .pullRequest = reference.stage { true } else { false }
    }

    private func load() async {
        await loader.load(reference, from: source)
        guard case .text(let presentation, _, let highlights) = loader.phase else { return }
        hunks = (presentation?.hunks ?? []).map { FileDiffHunk($0, fileName: file.name, highlights: highlights) }
    }
}
