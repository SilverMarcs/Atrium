import SwiftUI

/// A menu item's label for long text, such as a pull request's or a
/// subagent's title. Mac menus grow as wide as their longest item, so on the
/// Mac the text wraps at a narrow width onto two lines at most, ending in "…"
/// when more follows: the first line is the title, the second leads the
/// subtitle, above `detail`. Only the subtitle keeps line breaks in a Mac
/// menu. iOS menus wrap on their own.
struct MenuItemLabel: View {
    let text: String
    var detail: String?
    let icon: Image

    var body: some View {
        let lines = Self.lines(text)
        Label { Text(lines.first ?? text) } icon: { icon }
        let subtitle = (lines.dropFirst() + [detail].compactMap(\.self)).joined(separator: "\n")
        if !subtitle.isEmpty {
            Text(subtitle)
        }
    }

    #if os(macOS)
    private static func lines(_ text: String) -> [String] {
        let normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !normalized.isEmpty else { return [] }
        // Two narrow lines hold far fewer than 500 characters; bounding
        // avoids laying out giant pasted drafts on the main actor.
        let sample = String(normalized.prefix(500))
        let storage = NSTextStorage(string: sample, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 2
        container.lineBreakMode = .byTruncatingTail
        let layout = NSLayoutManager()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        let source = sample as NSString
        var lines: [String] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, glyphRange, _ in
            let truncated = layout.truncatedGlyphRange(inLineFragmentForGlyphAt: glyphRange.location)
            let visible = truncated.location == NSNotFound
                ? glyphRange
                : NSRange(location: glyphRange.location, length: truncated.location - glyphRange.location)
            let chars = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
            let line = source.substring(with: chars).trimmingCharacters(in: .whitespaces)
            lines.append(truncated.location == NSNotFound ? line : line + "…")
        }
        return lines
    }
    #else
    private static func lines(_ text: String) -> [String] { [text] }
    #endif
}
