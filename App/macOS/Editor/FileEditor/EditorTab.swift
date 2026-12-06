import SwiftUI

/// A file in a tab of a chat, or beside the Files tab's tree.
@MainActor
@Observable
final class EditorTab {
    let project: Project
    private(set) var fileURL: URL

    /// The file's text, kept with the tab so its edits outlive the view.
    let file = FileEditorLoadModel()
    /// Where its editor is scrolled to, for coming back to where it was
    /// after another tab showed.
    let scrollAnchor = EditorScrollAnchor()
    /// Shows a Markdown file rendered.
    var showsMarkdownPreview = false
    var saveError: String?

    /// Line to scroll to the top of the editor after the file loads, once,
    /// such as the line a link points at.
    var pendingScrollLine: Int?

    /// The file waiting for the user to save or drop unsaved changes; the
    /// current file itself when the tab is closing.
    private(set) var pendingURL: URL?
    @ObservationIgnored private var pendingNavigation: PendingNavigation?
    /// Takes the tab out of its chat's tabs, once nothing unsaved is left.
    @ObservationIgnored var onClose: () -> Void = {}

    init(_ fileURL: URL, project: Project) {
        self.fileURL = fileURL
        self.project = project
        load()
        // Used once, so coming back to the tab keeps where it was instead.
        scrollAnchor.onRequestsApplied = { [weak self] in
            self?.pendingScrollLine = nil
        }
    }

    var isDirty: Bool { file.hasUnsavedChanges }
    var showUnsavedAlert: Bool { pendingURL != nil }

    /// Shows another file in this tab, once the user saves or drops what's unsaved.
    func show(_ url: URL) {
        guard url != fileURL else { return }
        if isDirty {
            pendingURL = url
            pendingNavigation = .navigate(url)
        } else {
            go(to: url)
        }
    }

    /// Closes the tab, once the user saves or drops what's unsaved.
    func close() {
        if isDirty {
            pendingURL = fileURL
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
        pendingURL = nil
        pendingNavigation = nil
        switch navigation {
        case .close: onClose()
        case .navigate(let url): go(to: url)
        case .none: break
        }
    }

    func cancelDiscard() {
        pendingURL = nil
        pendingNavigation = nil
    }

    // MARK: - Private

    private enum PendingNavigation {
        case close
        case navigate(URL)
    }

    private func go(to url: URL) {
        fileURL = url
        load()
    }

    /// Reads a file as the tab comes to it, so showing the tab again finds
    /// it as it was.
    private func load() {
        showsMarkdownPreview = false
        file.load(fileURL, in: project)
    }
}

/// Opens a project's files in tabs of the chat on screen, from its
/// inspector or its replies.
@MainActor
final class ProjectEditor {
    struct Request {
        let url: URL
        var scrollLine: Int?
    }

    /// Set by the app, which knows the chat on screen.
    var open: (Request) -> Void = { _ in }

    func openFile(_ url: URL, scrollToLine line: Int? = nil) {
        open(Request(url: url, scrollLine: line))
    }
}
