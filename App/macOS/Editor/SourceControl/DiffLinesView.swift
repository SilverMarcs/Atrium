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

/// A diff's lines, read-only, as tall as they are at the width SwiftUI
/// offers: one column, or two kept level row for row. Long lines wrap, or
/// scroll sideways when Settings turns wrapping off.
struct DiffLinesText: NSViewRepresentable {
    let diff: RenderedDiff
    @AppStorage(EditorWrapLines.key) private var wrapsLines = EditorWrapLines.default

    func makeNSView(context: Context) -> DiffLinesContainer {
        DiffLinesContainer()
    }

    func updateNSView(_ view: DiffLinesContainer, context: Context) {
        view.show(diff, wrapsLines: wrapsLines)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DiffLinesContainer, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.layOut(width: width))
    }
}

/// Holds a diff's columns side by side, each row as tall as its taller side,
/// so the old and new lines of a row start level.
final class DiffLinesContainer: NSView {
    private var columns: [DiffColumnView] = []
    private let divider = NSBox()
    private var shown: (diff: RenderedDiff, wrapsLines: Bool)?
    /// The width last laid out and the height it took.
    private var laidOut: (width: CGFloat, height: CGFloat)?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        divider.boxType = .separator
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ diff: RenderedDiff, wrapsLines: Bool) {
        guard shown?.diff !== diff || shown?.wrapsLines != wrapsLines else { return }
        let isNewDiff = shown?.diff !== diff
        shown = (diff, wrapsLines)
        while columns.count < diff.columns.count {
            let column = DiffColumnView()
            addSubview(column)
            columns.append(column)
        }
        while columns.count > diff.columns.count {
            columns.removeLast().removeFromSuperview()
        }
        for (view, column) in zip(columns, diff.columns) {
            if isNewDiff { view.show(column, fontSize: diff.fontSize) }
            view.wrapsLines = wrapsLines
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

/// One column of a diff: its line numbers in a gutter that stays put, beside
/// its text, which scrolls sideways when its lines don't wrap.
final class DiffColumnView: NSView {
    private let gutter = DiffGutterView()
    private let scrollView = DiffScrollView()
    private let text = DiffLinesView()
    /// Whether long lines wrap; when they don't, the text scrolls sideways
    /// from its start.
    var wrapsLines = true {
        didSet {
            guard wrapsLines != oldValue else { return }
            scrollView.scrollsSideways = !wrapsLines
            scrollView.contentView.scroll(to: .zero)
            needsLayout = true
        }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        gutter.text = text
        scrollView.documentView = text
        addSubview(scrollView)
        addSubview(gutter)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ column: DiffColumnText, fontSize: CGFloat) {
        text.show(column, fontSize: fontSize)
        gutter.needsDisplay = true
        needsLayout = true
    }

    /// Lays the text out beside the gutter, `width` wide in all; how tall
    /// the column is, with room for a scroll bar that takes space.
    func layOut(width: CGFloat) -> CGFloat {
        let textWidth = max(width - text.gutterWidth, 0)
        let height = text.layOut(width: textWidth, wraps: wrapsLines)
        gutter.needsDisplay = true
        let takesScroller = text.contentWidth > textWidth && NSScroller.preferredScrollerStyle == .legacy
        return height + (takesScroller ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
    }

    func lineHeights() -> [CGFloat] {
        text.lineHeights()
    }

    func setPadding(_ padding: [CGFloat]?) {
        text.setPadding(padding)
        gutter.needsDisplay = true
    }

    override func layout() {
        super.layout()
        let gutterWidth = text.gutterWidth
        gutter.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
        scrollView.frame = NSRect(x: gutterWidth, y: 0, width: max(bounds.width - gutterWidth, 0), height: bounds.height)
        let visible = scrollView.contentSize
        text.frame.size = NSSize(width: max(text.contentWidth, visible.width), height: visible.height)
    }
}

/// A column's line numbers, staying put as its text scrolls sideways.
final class DiffGutterView: NSView {
    weak var text: DiffLinesView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        text?.drawRows(in: dirtyRect, width: bounds.width, numbers: true)
    }
}

/// Scrolls a column's text sideways only, passing up-and-down scrolling to
/// the list it sits in. A gesture keeps the direction it starts in.
final class DiffScrollView: NSScrollView {
    var scrollsSideways = false {
        didSet {
            hasHorizontalScroller = scrollsSideways
            horizontalScrollElasticity = scrollsSideways ? .automatic : .none
        }
    }
    /// Whether the gesture under way scrolls sideways; nil until it moves.
    private var sideways: Bool?

    init() {
        super.init(frame: .zero)
        contentView = DiffClipView()
        drawsBackground = false
        hasVerticalScroller = false
        autohidesScrollers = true
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || event.phase == .mayBegin { sideways = nil }
        let isGesture = !event.phase.isEmpty || !event.momentumPhase.isEmpty
        let moves = event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
        if (sideways == nil || !isGesture) && moves {
            sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        }
        // Events that don't move, such as a gesture's start and end, go to
        // both, so neither is left mid-gesture.
        if scrollsSideways && (sideways == true || !moves) {
            super.scrollWheel(with: event)
        }
        if !scrollsSideways || sideways != true || !moves {
            nextResponder?.scrollWheel(with: event)
        }
    }
}

/// Scrolls the list a column sits in, as well as the column, while a
/// selection is dragged past its edge: the column can't scroll up or down.
final class DiffClipView: NSClipView {
    override func autoscroll(with event: NSEvent) -> Bool {
        let scrolled = super.autoscroll(with: event)
        let list = enclosingScrollView?.enclosingScrollView?.contentView.autoscroll(with: event) ?? false
        return scrolled || list
    }
}

/// A column's text, read-only, with changed lines tinted and a rule where
/// lines of the file are skipped between hunks. It draws its gutter's line
/// numbers too, so both use the same layout.
final class DiffLinesView: NSTextView {
    private(set) var gutterWidth: CGFloat = 0
    /// How wide the text is as laid out, for scrolling sideways.
    private(set) var contentWidth: CGFloat = 0
    private var presentation = GitDiffPresentation(message: "")
    /// Where each line starts in the text, in UTF-16 units.
    private var lineStarts = [0]
    /// The lines, numbered from one, that follow lines of the file left out.
    private var gapLines: Set<Int> = []
    /// Space below each line that keeps it level with the other column's.
    private var padding: [CGFloat] = []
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

    /// Lays the text out `width` wide, wrapping or not; how tall it is.
    func layOut(width: CGFloat, wraps: Bool) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        let textWidth = wraps ? max(width - 4, 40) : CGFloat.greatestFiniteMagnitude
        if textContainer.size.width != textWidth {
            textContainer.size = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        if wraps {
            contentWidth = width
        } else {
            // The whole rect spans the container, which is as wide as it goes.
            var widest: CGFloat = 0
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: textContainer)) { _, usedRect, _, _, _ in
                widest = max(widest, usedRect.maxX)
            }
            contentWidth = ceil(widest) + 12
        }
        return ceil(used.height + textContainerInset.height * 2)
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
        drawRows(in: rect, width: bounds.width, numbers: false)
    }

    /// Tints the changed and filler lines crossing `rect`, `width` wide, rules
    /// the gaps between hunks, and with `numbers` numbers the lines
    /// right-aligned to `width`, in the current view, which shares this
    /// view's vertical position.
    func drawRows(in rect: NSRect, width: CGFloat, numbers: Bool) {
        guard let layoutManager, let textContainer, let textStorage else { return }
        let origin = textContainerOrigin
        let band = NSRect(x: 0, y: rect.minY - origin.y, width: 1, height: rect.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: band, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let numberAttributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: NSColor.secondaryLabelColor]
        var line = self.line(at: characters.location)
        while line < lineStarts.count, lineStarts[line] <= NSMaxRange(characters) {
            guard let (frame, firstHeight) = frame(ofLine: line, length: textStorage.length, width: width) else { break }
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
            if numbers, let lineNumber = presentation.lineNumbers[number].flatMap({ $0.new ?? $0.old }), lineNumber > 0 {
                let text = "\(lineNumber)" as NSString
                let size = text.size(withAttributes: numberAttributes)
                text.draw(at: NSPoint(x: width - 8 - size.width, y: frame.minY + (firstHeight - size.height) / 2),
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

    /// A line's rows, `width` wide, and how tall its first row is.
    private func frame(ofLine line: Int, length: Int, width: CGFloat) -> (NSRect, CGFloat)? {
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
        let frame = NSRect(x: 0, y: top.minY + textContainerOrigin.y, width: width, height: bottom.maxY - top.minY)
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
