import SwiftUI

/// A file's changes in an editor tab.
struct DiffPanel: View {
    let reference: GitDiffReference
    let tab: EditorTab
    @State private var columnLink = DiffColumnLink()

    private var project: Project { tab.project }
    private var loader: DiffLoadModel { tab.diff }

    private var fileExtension: String {
        reference.fileURL.pathExtension.lowercased()
    }

    private var hunkTarget: HunkTarget {
        HunkTarget(project: project, repository: reference.repositoryRootURL)
    }

    var body: some View {
        Group {
            switch loader.phase {
            case .idle, .loading:
                Color.clear
            case .image(let old, let new):
                ImageDiffView(old: old, new: new, kind: reference.kind)
            case .text(let presentation, let file):
                if presentation.string.isEmpty {
                    ContentUnavailableView {
                        Text("No diff available.")
                            .foregroundStyle(.secondary)
                    }
                } else if presentation.lineKinds.isEmpty {
                    ContentUnavailableView {
                        Text(presentation.string)
                            .foregroundStyle(.secondary)
                    }
                } else if tab.shownDiffLayout == .sideBySide {
                    sideBySide(presentation.sideBySide(), hunks: file?.hunks ?? [])
                } else {
                    CodeTextEditor(
                        presentation: presentation,
                        fileExtension: fileExtension,
                        hunks: file?.hunks ?? [],
                        reference: reference,
                        hunkTarget: hunkTarget,
                        scrollAnchor: tab.scrollAnchor,
                        onReload: reload
                    )
                    .underBars()
                }
            case .message(let text):
                ContentUnavailableView {
                    Text(text)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The old file on the left and the new one on the right, scrolling
    /// together. Long lines always wrap, and each row grows to its taller
    /// side, so the two stay level.
    private func sideBySide(_ columns: (old: GitDiffPresentation, new: GitDiffPresentation), hunks: [DiffHunk]) -> some View {
        HStack(spacing: 0) {
            CodeTextEditor(
                presentation: columns.old,
                fileExtension: fileExtension,
                hunks: hunks,
                reference: reference,
                hunkTarget: hunkTarget,
                column: DiffColumn(side: .old, link: columnLink),
                onReload: reload
            )
            .underBars()
            Divider()
            CodeTextEditor(
                presentation: columns.new,
                fileExtension: fileExtension,
                hunks: hunks,
                reference: reference,
                hunkTarget: hunkTarget,
                scrollAnchor: tab.scrollAnchor,
                column: DiffColumn(side: .new, link: columnLink),
                onReload: reload
            )
            .underBars()
        }
    }

    private func reload() async {
        await loader.reloadInPlace(reference, from: project.git.model)
    }
}
