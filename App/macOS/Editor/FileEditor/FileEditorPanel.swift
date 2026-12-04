import SwiftUI

/// A file from the project's host in an editor tab: editable on this Mac's
/// own host, read-only on any other, and reloaded when it changes there.
/// Its text is the tab's, so edits outlive this view.
struct FileEditorPanel: View {
    let fileURL: URL
    let tab: EditorTab
    @State private var gutterDiff: GutterDiffResult = .empty
    @Environment(\.editorFontSize) private var editorFontSize

    private var project: Project { tab.project }
    private var file: FileEditorLoadModel { tab.file }
    private var path: String { fileURL.filePath }

    var body: some View {
        @Bindable var file = file
        Group {
            switch file.phase {
            case .text where file.loadedURL != fileURL:
                // Still the last file's text, for the frame before this file starts loading.
                Color.clear
            case .text:
                if tab.showsMarkdownPreview {
                    MarkdownPreviewView(markdownText: file.content, fontSize: editorFontSize)
                } else {
                    CodeTextEditor(
                        text: $file.content,
                        documentID: fileURL,
                        fileExtension: fileURL.pathExtension.lowercased(),
                        isEditable: project.isLocal,
                        gutterDiff: gutterDiff,
                        highlightRequest: tab.highlightRequest,
                        scrollToLine: tab.pendingScrollLine,
                        scrollAnchor: tab.scrollAnchor,
                        hunkTarget: HunkTarget(project: project, repository: project.checkout(containing: fileURL)),
                        onReloadFromDisk: {
                            await file.reloadInPlace(fileURL, in: project)
                            await loadGutter()
                        },
                        onSave: tab.save
                    )
                    .underBars()
                }
            case .image(let image):
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .tooLarge(let bytes):
                unavailable("File Too Large", systemImage: "doc.badge.ellipsis",
                            description: "\(fileURL.lastPathComponent) is \(bytes.formatted(.byteCount(style: .file))) — too large to open in the editor.")
            case .binary:
                unavailable("Preview Not Available", systemImage: "doc",
                            description: "\(fileURL.lastPathComponent) can’t be displayed as text.")
            case .error(let message):
                ContentUnavailableView("Cannot Open File", systemImage: "exclamationmark.triangle", description: Text(message))
            case .idle, .loading:
                Color.clear
            }
        }
        .onChange(of: fileURL) { gutterDiff = .empty }
        .task(id: fileURL) {
            await project.host.follow(.file(workspaceID: project.workspaceID, path: path))
        }
        // Changes made on the host while another tab showed, and since.
        .onChange(of: project.host.fileRevisions[.file(workspaceID: project.workspaceID, path: path)], initial: true) {
            file.reloadIfUnchanged(fileURL, in: project)
        }
        .task(id: GutterID(url: file.loadedURL, repositories: project.repositories)) {
            await loadGutter()
        }
        // An edited preview is kept.
        .onChange(of: tab.isDirty) { _, dirty in
            if dirty { tab.pin() }
        }
    }

    private func unavailable(_ title: String, systemImage: String, description: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(description)
        } actions: {
            if project.isLocal {
                HStack {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                    Button("Open in Default App") { NSWorkspace.shared.open(fileURL) }
                }
            }
        }
    }

    private func loadGutter() async {
        guard case .text = file.phase,
              case .gutter(let staged, let unstaged) = try? await project.git(.gutterDiff(file: fileURL), in: project.checkout(containing: fileURL)) else {
            gutterDiff = .empty
            return
        }
        gutterDiff = GutterDiffParser.merge(
            unstaged: GutterDiffParser.parse(unstaged, stage: .unstaged),
            staged: GutterDiffParser.parse(staged, stage: .staged)
        )
    }
}

/// Reloads the gutter for a newly loaded file and whenever the project's Git status changes.
private struct GutterID: Equatable {
    let url: URL?
    let repositories: [GitRepositoryStatus]?
}
