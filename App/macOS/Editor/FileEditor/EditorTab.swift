import SwiftUI

/// What an editor tab shows.
enum EditorContent: Hashable {
    case file(URL)
    case diff(GitDiffReference)
}

/// Request to scroll to and highlight a match in the editor.
struct HighlightRequest: Equatable {
    let lineNumber: Int
    let columnRange: Range<Int>
}

/// A file or diff in a tab of the chat area, with its own way back and
/// forward through what it showed. A preview tab is taken over by the next
/// thing opened for a look, until it's kept: edited, saved or double-clicked.
@MainActor
@Observable
final class EditorTab {
    let project: Project
    private(set) var content: EditorContent
    private(set) var isPreview: Bool

    /// The file's text, kept with the tab so its edits outlive the view.
    let file = FileEditorLoadModel()
    let diff = DiffLoadModel()
    /// Where its editor is scrolled to: for opening a diff's file at the same
    /// place, and for coming back to where it was after another tab showed.
    let scrollAnchor = EditorScrollAnchor()
    /// How the tab lays out diffs once switched; nil follows the default in Settings.
    var diffLayout: DiffLayout?
    /// Shows a Markdown file rendered.
    var showsMarkdownPreview = false
    var saveError: String?

    /// Pending highlight to apply after the file loads, once.
    var highlightRequest: HighlightRequest?
    /// Pending line to scroll to the top of the editor after the file loads,
    /// once. Set when opening a file from the diff view so the editor lands
    /// at roughly the same place the diff was scrolled to.
    var pendingScrollLine: Int?

    private(set) var backStack: [EditorContent] = []
    private(set) var forwardStack: [EditorContent] = []
    /// Content waiting for the user to save or drop unsaved changes; the
    /// current content itself when the tab is closing.
    private(set) var pendingContent: EditorContent?
    @ObservationIgnored private var pendingNavigation: PendingNavigation?
    /// Takes the tab out of the chat area, once nothing unsaved is left.
    @ObservationIgnored var onClose: () -> Void = {}

    init(_ content: EditorContent, project: Project, isPreview: Bool) {
        self.content = content
        self.project = project
        self.isPreview = isPreview
        load()
        // Used once, so coming back to the tab keeps where it was instead.
        scrollAnchor.onRequestsApplied = { [weak self] in
            self?.highlightRequest = nil
            self?.pendingScrollLine = nil
        }
    }

    /// Only a file has unsaved changes; the file left for a diff keeps none.
    var isDirty: Bool {
        if case .file = content { file.hasUnsavedChanges } else { false }
    }

    /// How the tab lays out its diff: as switched in its toolbar, else as
    /// Settings opens diffs.
    var shownDiffLayout: DiffLayout {
        diffLayout ?? UserDefaults.standard.string(forKey: DiffLayout.key).flatMap(DiffLayout.init(rawValue:)) ?? .unified
    }
    var showUnsavedAlert: Bool { pendingContent != nil }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func pin() {
        isPreview = false
    }

    /// Shows something else in this tab, kept in its history.
    func show(_ newContent: EditorContent) {
        guard newContent != content else { return }
        if isDirty {
            pendingContent = newContent
            pendingNavigation = .navigate(newContent)
        } else {
            go(to: newContent)
        }
    }

    func openFile(_ url: URL, scrollToLine line: Int? = nil) {
        highlightRequest = nil
        pendingScrollLine = line
        show(.file(url))
    }

    func goBack() {
        guard let previous = backStack.last else { return }
        if isDirty {
            pendingContent = previous
            pendingNavigation = .back
        } else {
            performBack()
        }
    }

    func goForward() {
        guard let next = forwardStack.last else { return }
        if isDirty {
            pendingContent = next
            pendingNavigation = .forward
        } else {
            performForward()
        }
    }

    /// Closes the tab, once the user saves or drops what's unsaved.
    func close() {
        if isDirty {
            pendingContent = content
            pendingNavigation = .close
        } else {
            onClose()
        }
    }

    /// Saves the text as it is now: the unsaved-changes alert saves and then
    /// moves on, replacing the text before a later read of it could happen.
    func save() {
        guard project.isLocal, case .text = file.phase, let url = file.loadedURL else { return }
        let text = file.content
        pin()
        Task {
            do {
                try await file.save(text, to: url, in: project)
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    func confirmDiscard() {
        let navigation = pendingNavigation
        pendingContent = nil
        pendingNavigation = nil
        switch navigation {
        case .back: performBack()
        case .forward: performForward()
        case .close: onClose()
        case .navigate(let newContent): go(to: newContent)
        case .none: break
        }
    }

    func cancelDiscard() {
        pendingContent = nil
        pendingNavigation = nil
    }

    // MARK: - Private

    private enum PendingNavigation {
        case back, forward, close
        case navigate(EditorContent)
    }

    private func go(to newContent: EditorContent) {
        backStack.append(content)
        forwardStack.removeAll()
        content = newContent
        load()
    }

    private func performBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(content)
        content = previous
        load()
    }

    private func performForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(content)
        content = next
        load()
    }

    /// Reads its diff again in place, keeping where it's scrolled to.
    func reloadDiff() {
        guard case .diff(let reference) = content else { return }
        Task { await diff.reloadInPlace(reference, from: project.git.model) }
    }

    /// Reads a file or diff as the tab comes to it, so showing the tab again
    /// finds it as it was.
    private func load() {
        showsMarkdownPreview = false
        switch content {
        case .file(let url): file.load(url, in: project)
        case .diff(let reference): diff.load(reference, from: project.git.model)
        }
    }
}

/// Opens a project's files and diffs in the chat area of the chat on screen,
/// from its inspector or its replies.
@MainActor
final class ProjectEditor {
    struct Request {
        let content: EditorContent
        /// For a look, in the preview tab, rather than a tab of its own.
        let preview: Bool
        var scrollLine: Int?
        var highlight: HighlightRequest?
    }

    /// Set by the app, which knows the chat on screen.
    var open: (Request) -> Void = { _ in }
    /// Reads a file or diff again in the tabs showing it, where they are. Set by the app.
    var reload: (EditorContent) -> Void = { _ in }

    func openFile(_ url: URL, scrollToLine line: Int? = nil, preview: Bool = false) {
        open(Request(content: .file(url), preview: preview, scrollLine: line))
    }

    /// A search match, for a look.
    func openFileAndHighlight(_ url: URL, lineNumber: Int, columnRange: Range<Int>) {
        open(Request(content: .file(url), preview: true,
                     highlight: HighlightRequest(lineNumber: lineNumber, columnRange: columnRange)))
    }

    /// A file's changes, for a look.
    func openDiff(_ fileURL: URL, in repositoryRoot: URL, stage: GitDiffStage = .unstaged, kind: GitChangeKind = .modified) {
        open(Request(content: .diff(Self.reference(fileURL, in: repositoryRoot, stage: stage, kind: kind)), preview: true))
    }

    /// A file's changes read again where they show, such as once the branch
    /// they're taken from moved on.
    func reloadDiff(_ fileURL: URL, in repositoryRoot: URL, stage: GitDiffStage, kind: GitChangeKind) {
        reload(.diff(Self.reference(fileURL, in: repositoryRoot, stage: stage, kind: kind)))
    }

    private static func reference(_ fileURL: URL, in repositoryRoot: URL, stage: GitDiffStage, kind: GitChangeKind) -> GitDiffReference {
        GitDiffReference(
            repositoryRootURL: repositoryRoot,
            fileURL: fileURL,
            repositoryRelativePath: fileURL.relativePath(from: repositoryRoot),
            stage: stage,
            kind: kind
        )
    }
}
