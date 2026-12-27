import AppKit

struct SharedDiffLine {
    let content: String
    let kind: GitDiffLineKind?
    let oldLineNumber: Int?
    let newLineNumber: Int?
}

struct SharedDiffTextLayout {
    let gutterWidth: CGFloat
    let wrapsLines: Bool
    let fontSize: CGFloat
    let lineNumberFontSize: CGFloat

    static func popover(wrapsLines: Bool, fontSize: CGFloat) -> SharedDiffTextLayout {
        SharedDiffTextLayout(
            gutterWidth: 36,
            wrapsLines: wrapsLines,
            fontSize: fontSize,
            lineNumberFontSize: fontSize - 1
        )
    }
}

final class SharedDiffTextView: NSTextView {
    private var lineData: [SharedDiffLine] = []
    private var layoutStyle: SharedDiffTextLayout = .popover(wrapsLines: false, fontSize: EditorFontSize.default)

    func configure(lines: [SharedDiffLine], fileExtension: String, layout: SharedDiffTextLayout, width: CGFloat) {
        lineData = lines
        layoutStyle = layout

        appearance = NSApp.effectiveAppearance
        isEditable = false
        isSelectable = true
        isRichText = false
        font = NSFont.monospacedSystemFont(ofSize: layout.fontSize, weight: .regular)
        backgroundColor = .clear
        drawsBackground = false
        textColor = .labelColor
        textContainerInset = NSSize(width: layout.gutterWidth, height: 0)
        isVerticallyResizable = true
        isHorizontallyResizable = !layout.wrapsLines
        autoresizingMask = layout.wrapsLines ? [.width] : []

        if layout.wrapsLines {
            textContainer?.widthTracksTextView = true
        } else {
            textContainer?.widthTracksTextView = false
            textContainer?.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            minSize = NSSize(width: width, height: 0)
        }

        let source = lines.map(\.content).joined(separator: "\n")
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let attributed = NSMutableAttributedString(
            attributedString: SyntaxHighlighter.highlight(
                source,
                fileExtension: fileExtension,
                fontSize: layout.fontSize,
                isDark: isDark
            )
        )
        textStorage?.setAttributedString(attributed)
        applyInlineHighlights(lines: lines)

        let text = source as NSString
        layoutManager?.ensureLayout(forCharacterRange: NSRange(location: 0, length: text.length))
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            appearance = window.effectiveAppearance
            needsDisplay = true
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)

        guard let layoutManager, let textContainer else { return }

        let text = string as NSString
        let containerOrigin = textContainerOrigin
        let gutterWidth = layoutStyle.gutterWidth

        guard text.length > 0 else { return }

        let fullRange = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
        let charRange = layoutManager.characterRange(forGlyphRange: fullRange, actualGlyphRange: nil)

        let lineNumberAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: layoutStyle.lineNumberFontSize, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]

        // Lines come in order, so each one's index is counted on from the one before.
        var counted = (location: 0, lineIndex: 0)
        text.enumerateSubstrings(in: charRange, options: [.byLines, .substringNotRequired]) { _, substringRange, enclosingRange, _ in
            let lineIndex = self.lineIndex(forCharacterIndex: substringRange.location, countedTo: counted)
            counted = (substringRange.location, lineIndex)
            guard lineIndex < self.lineData.count else { return }

            let glyphRange = layoutManager.glyphRange(forCharacterRange: enclosingRange, actualCharacterRange: nil)
            var lineRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            lineRect.origin.y += containerOrigin.y

            let data = self.lineData[lineIndex]
            if let kind = data.kind {
                let backgroundColor = kind.color.withAlphaComponent(0.12)
                var backgroundRect = lineRect
                backgroundRect.origin.x = gutterWidth
                backgroundRect.size.width = self.bounds.width - gutterWidth
                backgroundColor.setFill()
                backgroundRect.fill()
            }

            let lineNumber = data.newLineNumber ?? data.oldLineNumber
            if let lineNumber {
                let string = "\(lineNumber)" as NSString
                let size = string.size(withAttributes: lineNumberAttributes)
                string.draw(
                    at: NSPoint(x: gutterWidth - size.width - 6, y: lineRect.minY),
                    withAttributes: lineNumberAttributes
                )
            }
        }
    }

    private func applyInlineHighlights(lines: [SharedDiffLine]) {
        guard let textStorage else { return }

        var lineOffsets: [Int] = []
        var offset = 0
        for line in lines {
            lineOffsets.append(offset)
            offset += (line.content as NSString).length + 1
        }

        func highlight(_ range: Range<Int>?, inLine index: Int, color: NSColor) {
            guard let range else { return }
            let nsRange = NSRange(location: lineOffsets[index] + range.lowerBound, length: range.count)
            guard nsRange.upperBound <= textStorage.length else { return }
            textStorage.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.22), range: nsRange)
        }

        // Each removed line beside the added line that replaced it; context
        // rows hold the same line on both sides.
        for row in SideBySideDiff.rows(of: Array(lines.indices), kind: { lines[$0].kind }) {
            guard let removedIndex = row.old, let addedIndex = row.new, removedIndex != addedIndex else { continue }
            let (oldRange, newRange) = InlineDiff.ranges(old: lines[removedIndex].content, new: lines[addedIndex].content)
            highlight(oldRange, inLine: removedIndex, color: .systemRed)
            highlight(newRange, inLine: addedIndex, color: .systemGreen)
        }
    }

    /// The line breaks before `index`, counted on from `start`, a location
    /// whose count is known, rather than from the start of the text.
    private func lineIndex(forCharacterIndex index: Int, countedTo start: (location: Int, lineIndex: Int) = (0, 0)) -> Int {
        let text = string as NSString
        let start = start.location <= index ? start : (location: 0, lineIndex: 0)
        var lineIndex = start.lineIndex
        var i = start.location
        while i < index && i < text.length {
            if text.character(at: i) == 0x0A {
                lineIndex += 1
            }
            i += 1
        }
        return lineIndex
    }
}
