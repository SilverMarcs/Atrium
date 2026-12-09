import SwiftUI

/// The editor and diffs follow the chat's font size, two points smaller.
enum EditorFontSize {
    static func matching(chat size: Double) -> CGFloat { CGFloat(size - 2) }
    static let `default` = matching(chat: ChatFontSize.default)
}

/// Whether the editor and diffs wrap long lines, set in Settings.
enum EditorWrapLines {
    static let key = "editorWrapLines"
    static let `default` = true
}

extension EnvironmentValues {
    @Entry var editorFontSize: CGFloat = EditorFontSize.default
    @Entry var fileTreeAction: (FileTreeAction) -> Void = { _ in }
    /// How far the toolbar and the chat area's tab strip reach over an
    /// editor laid out under them.
    @Entry var editorTopInset: CGFloat = 0
    /// Whether a chat's tab shows expanded in the chat's place rather than
    /// in the inspector.
    @Entry var isStageExpanded = false
    /// Opens what a chat's replies link to, and the pages its agent shows on their own.
    @Entry var chatLinks: ChatLinkOpener?
}

extension FocusedValues {
    @Entry var isMainWindow: Bool?
    @Entry var latestPromptEdit: LatestPromptEdit?
    /// Opens the scratchpad sheet of the chat on screen's project.
    @Entry var showScratchpad: (() -> Void)?
}
