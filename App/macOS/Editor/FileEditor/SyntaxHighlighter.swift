import AppKit
import Highlightr

/// Syntax highlighter backed by Highlightr (highlight.js).
///
/// Uses separate instances for light and dark themes so callers can switch
/// without mutating shared state mid-highlight. Callers pass `isDark` based on
/// the current appearance; views should re-invoke `highlight` when the
/// color scheme changes so existing buffers pick up the new palette.
enum SyntaxHighlighter {

    nonisolated(unsafe) private static let darkHighlighter: Highlightr? = {
        let h = Highlightr()
        h?.setTheme(to: "atom-one-dark")
        return h
    }()

    nonisolated(unsafe) private static let lightHighlighter: Highlightr? = {
        let h = Highlightr()
        h?.setTheme(to: "atom-one-light")
        return h
    }()

    /// Resolved from the running app's effective appearance. Views that know
    /// their own appearance (SwiftUI `colorScheme`, NSView `effectiveAppearance`)
    /// should pass `isDark` explicitly rather than relying on this fallback.
    static var isSystemDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: - Public

    nonisolated static func highlight(
        _ source: String,
        fileExtension: String,
        fontSize: CGFloat,
        isDark: Bool = isSystemDark
    ) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

        // Skip Highlightr when we don't know the language. Auto-detect scores
        // every grammar against the source — O(grammars × length) and brutal
        // on large files like project.pbxproj. Plain text is the right call.
        guard let language = languageName(for: fileExtension) else {
            return plain(source, font: font)
        }

        let highlighter = isDark ? darkHighlighter : lightHighlighter
        guard let highlighter,
              let highlighted = highlighter.highlight(source, as: language, fastRender: true) else {
            return plain(source, font: font)
        }

        let result = NSMutableAttributedString(attributedString: highlighted)
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: result.length))
        return result
    }

    /// Off-main-thread variant — callers should use this for any user-visible
    /// editor or diff render. Highlightr passes can take seconds on large
    /// buffers and would otherwise freeze the UI.
    static func highlightAsync(
        _ source: String,
        fileExtension: String,
        fontSize: CGFloat,
        isDark: Bool
    ) async -> NSAttributedString {
        await Task.detached(priority: .userInitiated) {
            highlight(source, fileExtension: fileExtension, fontSize: fontSize, isDark: isDark)
        }.value
    }

    /// Unstyled monospaced fallback — used as the immediate paint while an
    /// async highlight pass runs in the background.
    nonisolated static func plain(
        _ source: String,
        fontSize: CGFloat
    ) -> NSAttributedString {
        plain(source, font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular))
    }

    private nonisolated static func plain(_ source: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: source, attributes: [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ])
    }

    // MARK: - Language Mapping

    private static func languageName(for ext: String) -> String? {
        CodeLanguage.highlightName(forExtension: ext)
    }
}
