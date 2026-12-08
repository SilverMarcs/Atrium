import AppKit
import SwiftUI

/// One column of a diff ready to show: its lines and their highlighted text.
struct DiffColumnText {
    let presentation: GitDiffPresentation
    let text: NSAttributedString
    /// Where each line starts in the text, in UTF-16 units.
    let lineStarts: [Int]
}

/// A file's diff ready to show: one column, or the old file's beside the new one's.
final class RenderedDiff {
    let columns: [DiffColumnText]
    let fontSize: CGFloat

    init(columns: [DiffColumnText], fontSize: CGFloat) {
        self.columns = columns
        self.fontSize = fontSize
    }

    /// Highlights a diff's lines, off the main thread, laid out as `layout`.
    static func render(_ presentation: GitDiffPresentation, fileExtension: String, layout: DiffLayout,
                       fontSize: CGFloat, isDark: Bool) async -> RenderedDiff {
        let sides = layout == .sideBySide ? presentation.sideBySide() : nil
        let presentations = sides.map { [$0.old, $0.new] } ?? [presentation]
        // Decided once, so both columns of a minified file made readable look alike.
        let highlights = presentation.string.utf16
            .split(separator: 0x0A, omittingEmptySubsequences: false)
            .allSatisfy { $0.count <= longestHighlightedLine }
        var columns: [DiffColumnText] = []
        for presentation in presentations {
            let highlighted = highlights
                ? await SyntaxHighlighter.highlightAsync(
                    presentation.string, fileExtension: fileExtension, fontSize: fontSize, isDark: isDark
                )
                : SyntaxHighlighter.plain(presentation.string, fontSize: fontSize)
            let text = NSMutableAttributedString(attributedString: highlighted)
            let string = text.string as NSString
            var lineStarts = [0]
            for index in 0..<string.length where string.character(at: index) == 0x0A {
                lineStarts.append(index + 1)
            }
            markInlineChanges(of: presentation, in: text, lineStarts: lineStarts)
            columns.append(DiffColumnText(presentation: presentation, text: text, lineStarts: lineStarts))
        }
        return RenderedDiff(columns: columns, fontSize: fontSize)
    }

    /// A line longer than this, in UTF-16 units, leaves the diff unhighlighted:
    /// TextKit lays out one line's many color runs in time that grows with the
    /// square of its length, on the main thread, so a minified file's line froze
    /// the app (a 400 KB line took 6 s, 1 MB took 48 s; plain, under 1.5 s).
    private static let longestHighlightedLine = 5_000

    /// Tints the part of each changed line that differs from the line it replaced.
    private static func markInlineChanges(of presentation: GitDiffPresentation, in text: NSMutableAttributedString,
                                          lineStarts: [Int]) {
        for (line, change) in presentation.inlineChanges where line - 1 < lineStarts.count {
            guard let kind = presentation.lineKinds[line] else { continue }
            let range = NSRange(location: lineStarts[line - 1] + change.lowerBound, length: change.count)
            guard range.upperBound <= text.length else { continue }
            text.addAttribute(.backgroundColor, value: kind.color.withAlphaComponent(0.22), range: range)
        }
    }
}

/// A diff's lines, read-only and wrapping, as tall as they are at the width
/// SwiftUI offers: one column, or two kept level row for row.
struct DiffLinesText: NSViewRepresentable {
    let diff: RenderedDiff

    func makeNSView(context: Context) -> DiffLinesContainer {
        DiffLinesContainer()
    }

    func updateNSView(_ view: DiffLinesContainer, context: Context) {
        view.show(diff)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DiffLinesContainer, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.layOut(width: width))
    }
}

/// Holds a diff's columns side by side, each row as tall as its taller side,
/// so the old and new lines of a row start level.
final class DiffLinesContainer: NSView {
    private var columns: [DiffLinesView] = []
    private let divider = NSBox()
    private var shown: RenderedDiff?
    /// The width last laid out and the height it took.
    private var laidOut: (width: CGFloat, height: CGFloat)?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        divider.boxType = .separator
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ diff: RenderedDiff) {
        guard diff !== shown else { return }
        shown = diff
        while columns.count < diff.columns.count {
            let column = DiffLinesView()
            addSubview(column)
            columns.append(column)
        }
        while columns.count > diff.columns.count {
            columns.removeLast().removeFromSuperview()
        }
        for (view, column) in zip(columns, diff.columns) {
            view.show(column, fontSize: diff.fontSize)
        }
        divider.isHidden = columns.count < 2
        laidOut = nil
        needsLayout = true
    }

    /// Lays the columns out `width` wide, row for row; how tall they are.
    func layOut(width: CGFloat) -> CGFloat {
        if let laidOut, laidOut.width == width { return laidOut.height }
        let columnWidth = columnWidth(in: width)
        for column in columns { column.setPadding(nil) }
        let heights = columns.map { column in
            _ = column.layOut(width: columnWidth)
            return column.lineHeights()
        }
        if heights.count == 2, heights[0].count == heights[1].count {
            columns[0].setPadding(zip(heights[0], heights[1]).map { max($1 - $0, 0) })
            columns[1].setPadding(zip(heights[0], heights[1]).map { max($0 - $1, 0) })
        }
        let height = columns.map { $0.layOut(width: columnWidth) }.max() ?? 0
        laidOut = (width, height)
        return height
    }

    override func layout() {
        super.layout()
        let height = layOut(width: bounds.width)
        let columnWidth = columnWidth(in: bounds.width)
        for (index, column) in columns.enumerated() {
            column.frame = NSRect(x: CGFloat(index) * (columnWidth + 1), y: 0, width: columnWidth, height: max(height, bounds.height))
        }
        divider.frame = NSRect(x: columnWidth, y: 0, width: 1, height: bounds.height)
    }

    private func columnWidth(in width: CGFloat) -> CGFloat {
        columns.count < 2 ? width : floor((width - 1) / 2)
    }
}

/// One column of a diff: read-only text with each line's number in a
/// gutter, changed lines tinted, and a rule where lines of the file are
/// skipped between hunks.
final class DiffLinesView: NSTextView {
    private var presentation = GitDiffPresentation(message: "")
    /// Where each line starts in the text, in UTF-16 units.
    private var lineStarts = [0]
    /// The lines, numbered from one, that follow lines of the file left out.
    private var gapLines: Set<Int> = []
    /// Space below each line that keeps it level with the other column's.
    private var padding: [CGFloat] = []
    private var gutterWidth: CGFloat = 0
    private var numberFont = NSFont.monospacedDigitSystemFont(ofSize: EditorFontSize.default - 1, weight: .regular)

    init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = false
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = NSSize(width: 0, height: 4)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var textContainerOrigin: NSPoint {
        NSPoint(x: gutterWidth, y: textContainerInset.height)
    }

    func show(_ column: DiffColumnText, fontSize: CGFloat) {
        presentation = column.presentation
        textStorage?.setAttributedString(column.text)
        lineStarts = column.lineStarts
        padding = Array(repeating: 0, count: lineStarts.count)
        gapLines = Self.gapLines(in: presentation, count: lineStarts.count)
        numberFont = .monospacedDigitSystemFont(ofSize: fontSize - 1, weight: .regular)
        let largest = presentation.lineNumbers.values.map { max($0.old ?? 0, $0.new ?? 0) }.max() ?? 0
        let digits = max(String(largest).count, 2)
        gutterWidth = ceil(("0" as NSString).size(withAttributes: [.font: numberFont]).width * CGFloat(digits)) + 16
        needsDisplay = true
    }

    /// Lays the text out to fit `width`; how tall it is.
    func layOut(width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let textWidth = max(width - gutterWidth - 4, 40)
        if textContainer.size.width != textWidth {
            textContainer.size = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height + textContainerInset.height * 2)
    }

    /// How tall each line is as laid out, padding included.
    func lineHeights() -> [CGFloat] {
        guard let layoutManager, let textContainer else { return [] }
        var heights = [CGFloat](repeating: 0, count: lineStarts.count)
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { rect, _, _, glyphs, _ in
            let line = self.line(at: layoutManager.characterIndexForGlyph(at: glyphs.location))
            heights[line] += rect.height
        }
        // An empty last line has no glyphs, only the extra fragment.
        if lineStarts.last == (string as NSString).length {
            heights[heights.count - 1] = layoutManager.extraLineFragmentRect.height
        }
        return heights
    }

    /// Sets the space below each line, or none for nil.
    func setPadding(_ newPadding: [CGFloat]?) {
        guard let textStorage else { return }
        let newPadding = newPadding ?? Array(repeating: 0, count: lineStarts.count)
        guard newPadding.count == padding.count, newPadding != padding else { return }
        textStorage.beginEditing()
        for line in padding.indices where padding[line] != newPadding[line] {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = newPadding[line]
            textStorage.addAttribute(.paragraphStyle, value: style, range: range(ofLine: line))
        }
        textStorage.endEditing()
        padding = newPadding
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let textStorage else { return }
        let origin = textContainerOrigin
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let numberAttributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.secondaryLabelColor]
        var line = self.line(at: characters.location)
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(characters) {
            guard let (frame, firstHeight) = frame(ofLine: line, length: textStorage.length) else { break }
            let number = line + 1
            if presentation.fillerLines.contains(number) {
                NSColor.labelColor.withAlphaComponent(0.04).setFill()
                frame.fill()
            } else if let kind = presentation.lineKinds[number] {
                kind.color.withAlphaComponent(0.12).setFill()
                frame.fill()
            }
            if gapLines.contains(number) {
                NSColor.separatorColor.setFill()
                NSRect(x: 0, y: frame.minY, width: frame.width, height: 1).fill()
            }
            // An added file's old side counts from 0, which isn't a line.
            if let lineNumber = presentation.lineNumbers[number].flatMap({ $0.new ?? $0.old }), lineNumber > 0 {
                let text = "\(lineNumber)" as NSString
                let size = text.size(withAttributes: numberAttributes)
                text.draw(at: NSPoint(x: gutterWidth - 8 - size.width, y: frame.minY + (firstHeight - size.height) / 2),
                          withAttributes: numberAttributes)
            }
            line += 1
        }
    }

    // MARK: - Lines

    /// The line, from zero, holding a character.
    private func line(at character: Int) -> Int {
        var low = 0, high = lineStarts.count
        while low < high {
            let middle = (low + high) / 2
            if lineStarts[middle] <= character { low = middle + 1 } else { high = middle }
        }
        return max(low - 1, 0)
    }

    private func range(ofLine line: Int) -> NSRange {
        let length = (string as NSString).length
        let end = line + 1 < lineStarts.count ? lineStarts[line + 1] : length
        return NSRange(location: lineStarts[line], length: end - lineStarts[line])
    }

    /// A line's rows across the view's width, and how tall its first row is.
    private func frame(ofLine line: Int, length: Int) -> (NSRect, CGFloat)? {
        guard let layoutManager else { return nil }
        let top: NSRect
        let bottom: NSRect
        let firstHeight: CGFloat
        if lineStarts[line] >= length {
            top = layoutManager.extraLineFragmentRect
            bottom = top
            firstHeight = layoutManager.extraLineFragmentUsedRect.height
        } else {
            let glyphs = layoutManager.glyphRange(forCharacterRange: range(ofLine: line), actualCharacterRange: nil)
            guard glyphs.length > 0 else { return nil }
            top = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            bottom = layoutManager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            firstHeight = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil).height
        }
        let frame = NSRect(x: 0, y: top.minY + textContainerOrigin.y, width: bounds.width, height: bottom.maxY - top.minY)
        return (frame, firstHeight)
    }

    /// The lines that follow lines of the file left out between hunks: where
    /// either side's numbering jumps.
    private static func gapLines(in presentation: GitDiffPresentation, count: Int) -> Set<Int> {
        var gaps: Set<Int> = []
        var lastOld: Int?
        var lastNew: Int?
        for line in 1...max(count, 1) {
            guard let numbers = presentation.lineNumbers[line] else { continue }
            if let old = numbers.old {
                if let lastOld, old != lastOld + 1 { gaps.insert(line) }
                lastOld = old
            }
            if let new = numbers.new {
                if let lastNew, new != lastNew + 1 { gaps.insert(line) }
                lastNew = new
            }
        }
        return gaps
    }
}
