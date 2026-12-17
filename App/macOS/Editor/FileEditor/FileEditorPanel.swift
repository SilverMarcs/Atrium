import SwiftUI

/// A file from the project's host in an editor tab: editable on this Mac's
/// own host, read-only on any other, and reloaded when it changes there.
/// Its text is the tab's, so edits outlive this view.
struct FileEditorPanel: View {
    let fileURL: URL
    let tab: EditorTab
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
                        scrollToLine: tab.pendingScrollLine,
                        scrollAnchor: tab.scrollAnchor,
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
        .task(id: fileURL) {
            await project.host.follow(.file(workspaceID: project.workspaceID, path: path))
        }
        // Changes made on the host while another tab showed, and since.
        .onChange(of: project.host.fileRevisions[.file(workspaceID: project.workspaceID, path: path)], initial: true) {
            file.reloadIfUnchanged(fileURL, in: project)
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
}
