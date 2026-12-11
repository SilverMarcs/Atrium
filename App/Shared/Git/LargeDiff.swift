import Foundation

/// When a diff or file is too big to draw the usual way, the same on Mac and
/// iOS. Text lays out a line's many color runs in time that grows with the
/// square of its length, on the main thread, so a minified file's one line
/// froze the app (on the Mac a 400 KB line took 6 s and 1 MB took 48 s; plain,
/// under 1.5 s). Such text is drawn plain, and diffs this big stay folded.
nonisolated enum LargeDiff {
    /// A line longer than this, in UTF-16 units, leaves the text unhighlighted.
    private static let longestHighlightedLine = 5_000
    /// Diffs changing more lines than this stay folded until asked for.
    private static let lineCount = 400
    /// Diffs bigger than this, in bytes, stay folded too, though they change
    /// few lines.
    private static let byteCount = 256 * 1024

    /// Whether every line of the text is short enough to highlight.
    static func canHighlight(_ text: String) -> Bool {
        text.utf16.split(separator: 0x0A, omittingEmptySubsequences: false)
            .allSatisfy { $0.count <= longestHighlightedLine }
    }

    /// Why a diff this big stays folded; nil when it's small enough to draw.
    static func foldReason(changedLines: Int?, bytes: Int?) -> String? {
        if let changedLines, changedLines > lineCount {
            return "Large diff · \(changedLines) changed lines"
        }
        if let bytes, bytes > byteCount {
            return "Large diff · \(bytes.formatted(.byteCount(style: .file)))"
        }
        return nil
    }
}
