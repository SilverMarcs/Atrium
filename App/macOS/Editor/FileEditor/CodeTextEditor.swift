import AppKit
import SwiftUI

/// NSView subclass that fires a callback whenever AppKit changes its frame
/// size. SwiftUI's `updateNSView` is not reliably re-invoked when the
/// container resizes (e.g. when the editor first takes the chat area's size
/// or when the source-control inspector swaps in a new editor instance), so
/// the editor used to be stuck rendering whatever broken state was cached at
/// the bad initial size. This callback gives us a deterministic hook to
/// re-run the layout pass once the geometry is actually usable.
final class LayoutAwareContainer: NSView {
    var onResize: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { onResize?() }
    }

    /// The toolbar the editor scrolls under is the window's to measure.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onResize?() }
    }
}

/// Bridges an editor's scroll position to what's outside it: the toolbar's
/// "Open File", which pulls a diff's top line on click, and the editor's
/// tab, which gets each file or diff back to where it was when the tab shows
/// again, as only the tab shown has its editor.
final class EditorScrollAnchor {
    /// Installed by a diff editor as it appears: its new-file top line.
    var provider: (() -> Int?)?
    /// The editor applied the tab's highlight or line to scroll to.
    var onRequestsApplied: (() -> Void)?
    /// The line at the top of each file or diff as its editor went away.
    private var topLines: [EditorContent: Int] = [:]

    func currentNewFileLine() -> Int? { provider?() }

    func leave(_ content: EditorContent, topLine: Int?) {
        topLines[content] = topLine
    }

    func takeTopLine(of content: EditorContent) -> Int? {
        topLines.removeValue(forKey: content)
    }
}

/// Which column of a side-by-side diff an editor shows, and the link that
/// keeps it level with the other one.
struct DiffColumn {
    enum Side { case old, new }
    let side: Side
    let link: DiffColumnLink
}

/// Links the two columns of a side-by-side diff. They scroll together, and
/// each row is as tall as its taller side: a line that wraps onto more rows
/// on one side is padded below its text on the other, so every row's old and
/// new lines start level. The padding lives in the layout, as paragraph
/// spacing this delegate supplies, so re-highlighting the text keeps it.
final class DiffColumnLink: NSObject, NSLayoutManagerDelegate {
    private weak var old: EditorTextView?
    private weak var new: EditorTextView?
    /// Each column's row starts and the padding below each row, by layout manager.
    private var rows: [ObjectIdentifier: Rows] = [:]
    private var isSyncingScroll = false
    private var isAlignmentScheduled = false
    /// The new column's first change, scrolled to once the rows first line up.
    private var pendingFirstChange: Int?

    private struct Rows {
        var starts: [Int]
        var padding: [CGFloat]
    }

    func attach(_ textView: EditorTextView, as side: DiffColumn.Side) {
        switch side {
        case .old: old = textView
        case .new: new = textView
        }
        textView.layoutManager?.delegate = self
    }

    func scrollToFirstChangeOnceAligned(_ line: Int?) {
        pendingFirstChange = line
    }

    func didScroll(_ source: NSScrollView) {
        guard !isSyncingScroll else { return }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        let origin = source.contentView.bounds.origin
        for scrollView in [old, new].compactMap({ $0?.enclosingScrollView }) where scrollView !== source {
            let clipView = scrollView.contentView
            guard clipView.bounds.origin != origin else { continue }
            let target = NSRect(origin: origin, size: clipView.bounds.size)
            clipView.setBoundsOrigin(clipView.constrainBoundsRect(target).origin)
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    /// Lines up the rows again once the current pass is over, as after a
    /// column's text, font or width changes. Requests in one pass coalesce.
    func setNeedsAlignment() {
        guard !isAlignmentScheduled else { return }
        isAlignmentScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isAlignmentScheduled = false
            alignRows()
        }
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        paragraphSpacingAfterGlyphAt glyphIndex: Int,
        withProposedLineFragmentRect rect: NSRect
    ) -> CGFloat {
        guard let rows = rows[ObjectIdentifier(layoutManager)] else { return 0 }
        let character = layoutManager.characterIndexForGlyph(at: glyphIndex)
        var low = 0, high = rows.starts.count
        while low < high {
            let middle = (low + high) / 2
            if rows.starts[middle] <= character { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? rows.padding[low - 1] : 0
    }

    private func alignRows() {
        guard let old, let new,
              let oldHeights = naturalHeights(of: old), let newHeights = naturalHeights(of: new),
              oldHeights.count == newHeights.count
        else { return }
        pad(old, toMatch: newHeights, own: oldHeights)
        pad(new, toMatch: oldHeights, own: newHeights)
        if let line = pendingFirstChange {
            pendingFirstChange = nil
            new.scrollToLine(max(line - 3, 1))
        }
        // Padding changes the columns' heights, which can move either one.
        if let scrollView = new.enclosingScrollView {
            didScroll(scrollView)
        }
    }

    /// How tall each row's text is in `textView`, without its padding.
    private func naturalHeights(of textView: EditorTextView) -> [CGFloat]? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer else { return nil }
        let id = ObjectIdentifier(layoutManager)
        let text = textView.string as NSString
        var starts = [0]
        for index in 0..<text.length where text.character(at: index) == 0x0A {
            starts.append(index + 1)
        }
        // New text: its layout used padding meant for other rows.
        if let current = rows[id], current.starts != starts {
            rows[id] = nil
            layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: text.length), actualCharacterRange: nil)
        }

        layoutManager.ensureLayout(for: container)
        var heights = [CGFloat](repeating: 0, count: starts.count)
        var row = 0
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            let character = layoutManager.characterIndexForGlyph(at: glyphs.location)
            while row + 1 < starts.count, starts[row + 1] <= character { row += 1 }
            heights[row] += rect.height
        }
        if text.length == 0 || text.character(at: text.length - 1) == 0x0A {
            heights[starts.count - 1] = layoutManager.extraLineFragmentRect.height
        }
        if let padding = rows[id]?.padding {
            for row in heights.indices { heights[row] -= padding[row] }
        } else {
            rows[id] = Rows(starts: starts, padding: Array(repeating: 0, count: starts.count))
        }
        return heights
    }

    private func pad(_ textView: EditorTextView, toMatch other: [CGFloat], own: [CGFloat]) {
        guard let layoutManager = textView.layoutManager, var current = rows[ObjectIdentifier(layoutManager)] else { return }
        let length = (textView.string as NSString).length
        for row in own.indices {
            let padding = max(other[row] - own[row], 0).rounded()
            guard abs(current.padding[row] - padding) > 0.5 else { continue }
            current.padding[row] = padding
            let start = current.starts[row]
            let end = row + 1 < current.starts.count ? current.starts[row + 1] : length
            layoutManager.invalidateLayout(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
        }
        rows[ObjectIdentifier(layoutManager)] = current
        textView.needsDisplay = true
    }
}

struct CodeTextEditor: NSViewRepresentable {
    private enum Mode {
        case editable(gutterDiff: GutterDiffResult, highlightRequest: HighlightRequest?)
        case diff(
            presentation: GitDiffPresentation,
            hunks: [DiffHunk],
            reference: GitDiffReference,
            hunkTarget: HunkTarget,
            onReload: () async -> Void
        )
    }

    private let text: Binding<String>?
    private let documentID: AnyHashable?
    let fileExtension: String
    private let mode: Mode
    private let isEditable: Bool
    /// Where the gutter's hunks are staged, unstaged or discarded.
    private let hunkTarget: HunkTarget?
    private let onReloadFromDisk: (() async -> Void)?
    private let onSave: (() -> Void)?
    /// Editable mode: line to pin to the top once the file finishes loading
    /// (handed over from the diff view). Nil in diff mode.
    private let scrollToTopLine: Int?
    /// Where the editor's tab keeps its scroll position, and a diff's top
    /// line for the toolbar's "Open File".
    private let scrollAnchor: EditorScrollAnchor?
    /// Diff mode: the column of a side-by-side diff shown. Its lines always
    /// wrap, and only the new column has the minimap.
    private var column: DiffColumn?
    @Environment(\.editorFontSize) private var fontSize
    @Environment(\.editorTopInset) private var topInset
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("editorWrapLines") private var wrapLines: Bool = true

    private var isDark: Bool { colorScheme == .dark }
    private var wrapsLines: Bool { column != nil || wrapLines }
    private var showsMinimap: Bool { column?.side != .old }
    private var minimapWidth: CGFloat { showsMinimap ? EditorTextViewConstants.minimapWidth : 0 }

    init(
        text: Binding<String>,
        documentID: AnyHashable,
        fileExtension: String,
        isEditable: Bool,
        gutterDiff: GutterDiffResult,
        highlightRequest: HighlightRequest?,
        scrollToLine: Int? = nil,
        scrollAnchor: EditorScrollAnchor? = nil,
        hunkTarget: HunkTarget?,
        onReloadFromDisk: (() async -> Void)? = nil,
        onSave: (() -> Void)? = nil
    ) {
        self.text = text
        self.documentID = documentID
        self.fileExtension = fileExtension
        self.isEditable = isEditable
        self.mode = .editable(gutterDiff: gutterDiff, highlightRequest: highlightRequest)
        self.hunkTarget = hunkTarget
        self.onReloadFromDisk = onReloadFromDisk
        self.onSave = onSave
        self.scrollToTopLine = scrollToLine
        self.scrollAnchor = scrollAnchor
    }

    init(
        presentation: GitDiffPresentation,
        fileExtension: String,
        hunks: [DiffHunk],
        reference: GitDiffReference,
        hunkTarget: HunkTarget,
        scrollAnchor: EditorScrollAnchor? = nil,
        column: DiffColumn? = nil,
        onReload: @escaping () async -> Void
    ) {
        self.column = column
        text = nil
        documentID = nil
        self.fileExtension = fileExtension
        isEditable = false
        self.hunkTarget = hunkTarget
        onReloadFromDisk = nil
        onSave = nil
        scrollToTopLine = nil
        self.scrollAnchor = scrollAnchor
        mode = .diff(
            presentation: presentation,
            hunks: hunks,
            reference: reference,
            hunkTarget: hunkTarget,
            onReload: onReload
        )
    }

    /// Keeps where the file or diff was scrolled to, for when its tab shows again.
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        // An editor gone before it laid anything out has no place to keep.
        guard coordinator.didConfigureMode, let content = coordinator.parent.anchorContent else { return }
        coordinator.parent.scrollAnchor?.leave(content, topLine: coordinator.textView?.topVisibleLine())
    }

    /// What the anchor keeps the scroll position under.
    private var anchorContent: EditorContent? {
        switch mode {
        case .editable: (documentID?.base as? URL).map(EditorContent.file)
        case .diff(_, _, let reference, _, _): .diff(reference)
        }
    }

    /// Where the file or diff was when its tab last showed.
    private func takeSavedTopLine() -> Int? {
        anchorContent.flatMap { scrollAnchor?.takeTopLine(of: $0) }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSView {
        let container = LayoutAwareContainer()
        container.autoresizesSubviews = true

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.autoresizingMask = [.width, .height]
        // Inset by `topInset`, set as it lays out.
        scrollView.automaticallyAdjustsContentInsets = false
        // The soft edge the chat's timeline has under the toolbar, rather
        // than AppKit's hard line there. NSScrollView has no public setting
        // for it yet, so through its own method, while it has it.
        let setPocketStyle = NSSelectorFromString("setScrollPocketStyle:onEdge:")
        if scrollView.responds(to: setPocketStyle) {
            typealias SetPocketStyle = @convention(c) (AnyObject, Selector, Int, Int) -> Void
            // Style 1 on edge 0: what the chat's scroll view reports for its top.
            unsafeBitCast(scrollView.method(for: setPocketStyle), to: SetPocketStyle.self)(scrollView, setPocketStyle, 1, 0)
        }

        let textContainer = NSTextContainer(
            containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = false
        textContainer.heightTracksTextView = false

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(textContainer)

        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(layoutManager)

        let contentSize = scrollView.contentSize
        let textView = EditorTextView(frame: NSRect(origin: .zero, size: contentSize), textContainer: textContainer)
        configureSharedTextView(textView, contentSize: contentSize)

        let minimap = EditorMinimap()
        minimap.autoresizingMask = [.minXMargin, .height]
        minimap.onScrollToFraction = { [weak scrollView] fraction in
            guard let scrollView, let documentView = scrollView.documentView else { return }
            let clipView = scrollView.contentView
            // Centered in what's below the bars the editor scrolls under.
            let hidden = scrollView.contentInsets.top
            let visibleHeight = clipView.bounds.height - hidden
            let target = NSRect(x: clipView.bounds.origin.x, y: fraction * documentView.frame.height - visibleHeight / 2 - hidden,
                                width: clipView.bounds.width, height: clipView.bounds.height)
            clipView.setBoundsOrigin(clipView.constrainBoundsRect(target).origin)
            scrollView.reflectScrolledClipView(clipView)
        }

        scrollView.documentView = textView
        container.addSubview(scrollView)
        container.addSubview(minimap)

        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        context.coordinator.minimap = minimap

        scrollView.contentView.postsBoundsChangedNotifications = true
        minimap.isHidden = !showsMinimap
        if let column { column.link.attach(textView, as: column.side) }
        context.coordinator.installScrollObserver(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        // Let the toolbar's "Open File" button pull the diff's current top
        // line on demand, without pushing a SwiftUI update on every scroll.
        if case .diff = mode {
            scrollAnchor?.provider = { [weak coordinator = context.coordinator] in
                coordinator?.topNewFileLine()
            }
        }

        // Don't call configureMode here. Loading the file's text in makeNSView
        // means setAttributedString runs against a textContainer that hasn't
        // been sized yet (scrollView.frame is still .zero until updateNSView
        // runs), so the initial layout passes use an unbounded container width.
        // Once updateNSView later runs applyWrapping, invalidateLayout marks
        // the glyphs dirty but the wide cached layout sticks until something
        // forces a fresh setAttributedString — which is why typing any
        // character (the rehighlight path) made the gutter cut-off go away.
        // Defer configureMode to updateNSView so text is laid out exactly once,
        // in the correctly sized container.

        container.onResize = { [weak coordinator = context.coordinator, weak container] in
            guard let coordinator, let container else { return }
            coordinator.parent.runLayoutPass(container: container, coordinator: coordinator)
        }
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.parent = self
        runLayoutPass(container: container, coordinator: context.coordinator, fromSwiftUI: true)
    }

    /// Shared layout pass invoked both from SwiftUI's `updateNSView` and from
    /// the container's frame-change callback. When `fromSwiftUI` is true and
    /// `didConfigureMode` is already set, also drive `updateMode` for any
    /// SwiftUI state changes (text binding, gutter diff, dark mode, etc).
    fileprivate func runLayoutPass(container: NSView, coordinator: Coordinator, fromSwiftUI: Bool = false) {
        guard let textView = coordinator.textView else { return }
        let bounds = container.bounds

        // The full width, so the bars' soft edge spans the minimap's column
        // too, as the chat's does; the text keeps clear of the minimap,
        // which lies over the scroll view below the bars.
        let scrollViewFrame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        let textWidth = bounds.width - minimapWidth
        coordinator.scrollView?.frame = scrollViewFrame
        // The text starts below the bars it scrolls under; the minimap stays below them.
        let insets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: minimapWidth)
        if let scrollView = coordinator.scrollView,
           scrollView.contentInsets.top != insets.top || scrollView.contentInsets.right != insets.right {
            let wasAtTop = scrollView.contentView.bounds.minY <= -scrollView.contentInsets.top
            scrollView.contentInsets = insets
            if wasAtTop { textView.scrollToTop() }
        }
        // AppKit's soft edge spans the scroll view's top safe area, which is
        // the toolbar's; the tab strip under it joins it there, as it does
        // over the chat's timeline.
        if let scrollView = coordinator.scrollView, let window = scrollView.window, let content = window.contentView {
            let toolbar = content.bounds.height - window.contentLayoutRect.height
            let strip = max(topInset - toolbar, 0)
            if scrollView.additionalSafeAreaInsets.top != strip {
                scrollView.additionalSafeAreaInsets = NSEdgeInsets(top: strip, left: 0, bottom: 0, right: 0)
            }
        }
        coordinator.minimap?.frame = NSRect(
            x: bounds.width - minimapWidth,
            y: 0,
            width: minimapWidth,
            height: max(bounds.height - topInset, 0)
        )

        updateSharedTextView(textView)

        // We need bounds.width > 0 (otherwise the NSRect normalization
        // shenanigans below kick in) AND room to fit at least the gutter
        // inset on both sides — without this, `applyWrapping` derives a
        // negative containerWidth (e.g. 16 - 96 = -80) and configureMode
        // caches a broken layout that doesn't recover when the real width
        // arrives. Check container.bounds.width, NOT scrollViewFrame.width:
        // NSRect(width: -16) normalizes to (x: -16, width: 16), so a
        // `scrollViewFrame.width > 0` guard passes even when bounds.width is
        // 0.
        guard let minimap = coordinator.minimap else { return }
        let minimumWidth = minimapWidth + 2 * textView.textContainerInset.width
        let geometryUsable = bounds.width >= minimumWidth

        if geometryUsable {
            applyWrapping(textView: textView, contentWidth: textWidth, coordinator: coordinator)
        }

        if !coordinator.didConfigureMode, geometryUsable {
            coordinator.didConfigureMode = true
            configureMode(textView: textView, minimap: minimap, coordinator: coordinator)
        } else if coordinator.didConfigureMode, fromSwiftUI {
            updateMode(textView: textView, coordinator: coordinator)
        }
        textView.needsDisplay = true
    }

    /// Toggles soft-wrap on the underlying NSTextView. When wrapping is on the
    /// text container width tracks the scroll view's content width; otherwise
    /// the text view is allowed to grow horizontally. Order of operations
    /// mirrors Apple's TextEdit sample — setting the container size before
    /// flipping `widthTracksTextView`, then explicitly resizing the text view
    /// frame and forcing the layout manager to re-flow when state changes.
    private func applyWrapping(textView: EditorTextView, contentWidth: CGFloat, coordinator: Coordinator) {
        guard let textContainer = textView.textContainer else { return }
        let layoutManager = textContainer.layoutManager
        let scrollViewHeight = coordinator.scrollView?.contentSize.height ?? 0

        let stateChanged = coordinator.lastWrapLines != wrapsLines
        let widthChanged = coordinator.lastWrapContentWidth != contentWidth
            || coordinator.lastWrapInset != textView.textContainerInset.width
            || coordinator.lastWrapFontSize != fontSize
        coordinator.lastWrapLines = wrapsLines
        coordinator.lastWrapContentWidth = contentWidth
        coordinator.lastWrapInset = textView.textContainerInset.width
        coordinator.lastWrapFontSize = fontSize

        if wrapsLines {
            let inset = textView.textContainerInset.width * 2
            let containerWidth = max(0, contentWidth - inset)
            textView.minSize = NSSize(width: 0, height: scrollViewHeight)
            textView.maxSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)
            textView.isHorizontallyResizable = false
            textContainer.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
            textContainer.widthTracksTextView = true
            let newHeight = max(textView.frame.height, scrollViewHeight)
            textView.setFrameSize(NSSize(width: contentWidth, height: newHeight))
        } else {
            textContainer.widthTracksTextView = false
            textContainer.containerSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            textView.minSize = NSSize(width: 0, height: scrollViewHeight)
            textView.isHorizontallyResizable = true
            textView.maxSize = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            if textView.frame.height < scrollViewHeight {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: scrollViewHeight))
            }
        }

        if (stateChanged || widthChanged), let layoutManager, let textStorage = textView.textStorage {
            layoutManager.textContainerChangedGeometry(textContainer)
            let fullRange = NSRange(location: 0, length: textStorage.length)
            layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)

            // invalidateLayout marks layout dirty but AppKit keeps the
            // cached glyph positions from the previous container width, so
            // the visible text stays clipped/offset until something forces a
            // fresh setAttributedString. Re-applying the existing storage
            // forces a real relayout while preserving selection.
            if coordinator.didConfigureMode, textStorage.length > 0 {
                let preservedRanges = textView.selectedRanges
                let snapshot = NSAttributedString(attributedString: textStorage)
                textStorage.setAttributedString(snapshot)
                textView.setSelectedRanges(preservedRanges, affinity: .downstream, stillSelecting: false)
            }

            layoutManager.ensureLayout(for: textContainer)
            textView.needsLayout = true
            textView.needsDisplay = true
            column?.link.setNeedsAlignment()
        }
    }

    private func configureSharedTextView(_ textView: EditorTextView, contentSize: NSSize) {
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textColor = .labelColor
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        // Preserve syntax highlighting under selection: only paint a background,
        // don't let AppKit override the foreground colors Highlightr applied.
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor.selectedTextBackgroundColor
        ]
        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.editorFontSize = fontSize
        textView.lineNumberFontSize = fontSize - 1
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = []

        // Set the gutter inset up front so the very first applyWrapping pass
        // (in updateNSView, before configureMode runs) computes the correct
        // container width = contentWidth - 2 * gutterInset. Otherwise the
        // first paint wraps at the full content width and lines extend past
        // the visible area until something forces a fresh setAttributedString
        // (e.g. the rehighlight after typing a character) — which is the
        // first-time-bottom-sheet-expansion gutter cut-off.
        applyGutter(to: textView)
    }

    private func updateSharedTextView(_ textView: EditorTextView) {
        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.editorFontSize = fontSize
        textView.lineNumberFontSize = fontSize - 1
        textView.fileExtension = fileExtension
        applyGutter(to: textView)
    }

    /// Makes the gutter as wide as this text's longest line number needs.
    private func applyGutter(to textView: EditorTextView) {
        let width: CGFloat
        switch mode {
        case .editable:
            let lineCount = (text?.wrappedValue.utf8.count { $0 == UInt8(ascii: "\n") } ?? 0) + 1
            textView.lineNumberDigits = String(lineCount).count
            width = textView.gutterWidth
        case .diff(let presentation, _, _, _, _):
            let largest = presentation.lineNumbers.values.lazy.map { max($0.old ?? 0, $0.new ?? 0) }.max() ?? 0
            textView.lineNumberDigits = String(largest).count
            width = textView.diffGutterWidth
        }
        if textView.textContainerInset.width != width {
            textView.textContainerInset = NSSize(width: width, height: 4)
        }
    }

    private func configureMode(textView: EditorTextView, minimap: EditorMinimap, coordinator: Coordinator) {
        switch mode {
        case .editable(let gutterDiff, let highlightRequest):
            textView.isEditable = isEditable
            textView.allowsUndo = true
            textView.isAutomaticQuoteSubstitutionEnabled = false
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.isAutomaticTextReplacementEnabled = false
            textView.isAutomaticSpellingCorrectionEnabled = false
            textView.delegate = coordinator
            textView.gutterDiff = gutterDiff
            textView.isDiffMode = false
            textView.diffLineKinds = [:]
            textView.diffLineNumbers = [:]
            textView.diffFillerLines = []
            textView.diffGutterClickHandler = nil
            textView.hunkTarget = hunkTarget
            textView.gutterDiffReloadHandler = onReloadFromDisk
            textView.saveHandler = onSave

            if let text {
                coordinator.applyHighlight(
                    source: text.wrappedValue,
                    fileExtension: fileExtension,
                    fontSize: fontSize,
                    isDark: isDark,
                    preserveSelection: false,
                    postProcess: { textView, _ in
                        textView.recomputeFolding()
                    }
                )
            }

            coordinator.updateMinimapMarkers(gutterDiff: gutterDiff, text: textView.string)

            if let highlightRequest {
                coordinator.lastAppliedHighlight = highlightRequest
                // applyHighlight above kicks off an async syntax pass that
                // ends with setAttributedString — running it after the find
                // indicator would dismiss the indicator overlay. Defer.
                coordinator.pendingFindHighlight = highlightRequest
            } else if let line = scrollToTopLine ?? takeSavedTopLine() {
                // Same deferral as the find indicator: finalizeInitialLayout
                // below resets scroll to the top, and the async highlight pass
                // re-applies the storage — so apply the scroll once both are
                // done, not now.
                coordinator.pendingScrollToTopLine = line
            }

            // Seed the bookkeeping that updateMode compares against, so the
            // first updateMode after any text edit doesn't incorrectly see
            // documentChanged/colorSchemeChanged as true and reset the
            // cursor to position 0 + scroll to top.
            coordinator.lastDocumentID = documentID
            coordinator.lastIsDark = isDark

            finalizeInitialLayout(textView: textView, coordinator: coordinator)

        case .diff(let presentation, let hunks, let reference, let hunkTarget, let onReload):
            textView.isEditable = false
            textView.allowsUndo = false
            textView.delegate = nil
            textView.gutterDiff = .empty
            textView.isDiffMode = true
            textView.diffLineKinds = presentation.lineKinds
            textView.diffLineNumbers = presentation.lineNumbers
            textView.diffFillerLines = presentation.fillerLines

            coordinator.presentation = presentation
            coordinator.hunks = hunks
            coordinator.reference = reference
            coordinator.hunkTarget = hunkTarget
            coordinator.onReload = onReload
            coordinator.buildHunkLookup()

            textView.diffGutterClickHandler = { [weak coordinator] renderLine, point in
                coordinator?.handleGutterClick(renderLine: renderLine, at: point)
            }

            coordinator.applyHighlight(
                source: presentation.string,
                fileExtension: fileExtension,
                fontSize: fontSize,
                isDark: isDark,
                preserveSelection: false,
                postProcess: { [link = column?.link] _, storage in
                    Self.applyInlineHighlights(to: storage, presentation: presentation)
                    link?.setNeedsAlignment()
                }
            )
            coordinator.lastIsDark = isDark

            coordinator.updateMinimapMarkers(lineKinds: Self.minimapLineKinds(of: presentation), text: presentation.string)

            if let line = takeSavedTopLine() {
                // Back where it was, once highlighted, as an editable file is.
                coordinator.pendingScrollToTopLine = line
            } else if let column {
                // Rows are padded level after layout; scroll once they are.
                if column.side == .new { column.link.scrollToFirstChangeOnceAligned(presentation.firstChangedLine) }
            } else {
                Task { @MainActor in
                    if let firstLine = presentation.firstChangedLine {
                        textView.scrollToLine(max(firstLine - 3, 1))
                    }
                }
            }

            coordinator.lastDocumentID = documentID

            finalizeInitialLayout(textView: textView, coordinator: coordinator)
        }

        minimap.totalLines = max(textView.string.components(separatedBy: "\n").count, 1)
    }

    /// Forces a fresh layout pass on the text view's contents and resets the
    /// scroll origin to the top-left. Call once after the very first
    /// setAttributedString in `configureMode`. Without this, the initial paint
    /// can show stale glyph positions cached from when the text container had
    /// its placeholder geometry, plus a non-zero clip view origin from
    /// AppKit's auto-scroll-to-selection during the first text load — which
    /// is what the post-edit re-highlight was inadvertently fixing.
    private func finalizeInitialLayout(textView: EditorTextView, coordinator: Coordinator) {
        if let layoutManager = textView.layoutManager,
           let textContainer = textView.textContainer,
           let textStorage = textView.textStorage,
           textStorage.length > 0 {
            let fullRange = NSRange(location: 0, length: textStorage.length)
            layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
            layoutManager.ensureLayout(for: textContainer)
        }

        if let scrollView = coordinator.scrollView {
            textView.scrollToTop()
            coordinator.minimap?.updateViewport(from: scrollView)
        }

        textView.needsLayout = true
        textView.needsDisplay = true
    }

    private func updateMode(textView: EditorTextView, coordinator: Coordinator) {
        let colorSchemeChanged = coordinator.lastIsDark != isDark
        let documentChanged = coordinator.lastDocumentID != documentID

        switch mode {
        case .editable(let gutterDiff, let highlightRequest):
            textView.isEditable = isEditable
            // Re-assert undo support every update, not just in configureMode.
            // The text view is reused across modes; once it has shown a diff
            // (allowsUndo = false) switching back to editable would otherwise
            // leave undo disabled — edits work but Cmd+Z does nothing.
            textView.allowsUndo = true
            textView.gutterDiff = gutterDiff
            textView.isDiffMode = false
            textView.diffLineKinds = [:]
            textView.diffLineNumbers = [:]
            textView.diffFillerLines = []
            textView.diffGutterClickHandler = nil
            textView.hunkTarget = hunkTarget
            textView.gutterDiffReloadHandler = onReloadFromDisk
            textView.saveHandler = onSave

            coordinator.updateMinimapMarkers(gutterDiff: gutterDiff, text: textView.string)

            let willApplyHighlight = text != nil && !coordinator.isEditing &&
                (textView.string != text!.wrappedValue || colorSchemeChanged || documentChanged)

            if let text, willApplyHighlight {
                coordinator.applyHighlight(
                    source: text.wrappedValue,
                    fileExtension: fileExtension,
                    fontSize: fontSize,
                    isDark: isDark,
                    preserveSelection: true,
                    preserveScroll: !documentChanged,
                    postProcess: { textView, _ in
                        textView.recomputeFolding()
                        textView.applyFoldAttributes()
                    }
                )
            }

            if let highlightRequest, highlightRequest != coordinator.lastAppliedHighlight {
                coordinator.lastAppliedHighlight = highlightRequest
                if willApplyHighlight {
                    // Defer: applyHighlight's async pass would dismiss the
                    // find indicator if scroll-and-highlight ran first.
                    coordinator.pendingFindHighlight = highlightRequest
                } else {
                    Task { @MainActor in
                        textView.scrollToLineAndHighlight(
                            lineNumber: highlightRequest.lineNumber,
                            columnRange: highlightRequest.columnRange
                        )
                        coordinator.parent.scrollAnchor?.onRequestsApplied?()
                    }
                }
            } else if documentChanged {
                coordinator.lastAppliedHighlight = nil
                Task { @MainActor in
                    textView.setSelectedRange(NSRange(location: 0, length: 0))
                    if let scrollView = coordinator.scrollView {
                        textView.scrollToTop()
                        coordinator.minimap?.updateViewport(from: scrollView)
                    } else {
                        textView.scrollToLine(1)
                    }
                }
            }

        case .diff(let presentation, let hunks, let reference, let hunkTarget, let onReload):
            textView.isEditable = false
            textView.allowsUndo = false
            textView.gutterDiff = .empty
            textView.isDiffMode = true
            textView.diffLineKinds = presentation.lineKinds
            textView.diffLineNumbers = presentation.lineNumbers
            textView.diffFillerLines = presentation.fillerLines

            let referenceChanged = coordinator.reference != reference
            coordinator.presentation = presentation
            coordinator.hunks = hunks
            coordinator.reference = reference
            coordinator.hunkTarget = hunkTarget
            coordinator.onReload = onReload
            coordinator.buildHunkLookup()

            if textView.string != presentation.string || colorSchemeChanged {
                coordinator.applyHighlight(
                    source: presentation.string,
                    fileExtension: fileExtension,
                    fontSize: fontSize,
                    isDark: isDark,
                    preserveSelection: false,
                    preserveScroll: !referenceChanged,
                    postProcess: { [link = column?.link] _, storage in
                        Self.applyInlineHighlights(to: storage, presentation: presentation)
                        link?.setNeedsAlignment()
                    }
                )
            }

            coordinator.updateMinimapMarkers(lineKinds: Self.minimapLineKinds(of: presentation), text: presentation.string)
        }

        coordinator.lastDocumentID = documentID
        coordinator.lastIsDark = isDark
    }

    private static func applyInlineHighlights(to textStorage: NSTextStorage?, presentation: GitDiffPresentation) {
        guard let textStorage, textStorage.length > 0 else { return }
        let text = textStorage.string as NSString
        var lineStarts: [Int] = [0]
        for i in 0..<text.length where text.character(at: i) == 0x0A {
            lineStarts.append(i + 1)
        }
        for (line, change) in presentation.inlineChanges where line - 1 < lineStarts.count {
            guard let kind = presentation.lineKinds[line] else { continue }
            let range = NSRange(location: lineStarts[line - 1] + change.lowerBound, length: change.count)
            guard range.upperBound <= textStorage.length else { continue }
            textStorage.addAttribute(.backgroundColor, value: kind.color.withAlphaComponent(0.22), range: range)
        }
    }

    /// The minimap's marks: each changed line, and in a side-by-side column
    /// each blank, which stands for a line the other column removed or added.
    private static func minimapLineKinds(of presentation: GitDiffPresentation) -> [Int: GitDiffLineKind] {
        var kinds = presentation.lineKinds
        for line in presentation.fillerLines { kinds[line] = .removed }
        return kinds
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextEditor
        weak var textView: EditorTextView?
        weak var scrollView: NSScrollView?
        weak var minimap: EditorMinimap?
        var isEditing = false
        var didConfigureMode = false
        var lastAppliedHighlight: HighlightRequest?
        var pendingFindHighlight: HighlightRequest?
        var pendingScrollToTopLine: Int?
        var lastDocumentID: AnyHashable?
        var lastWrapLines: Bool?
        var lastWrapContentWidth: CGFloat?
        var lastWrapInset: CGFloat?
        var lastWrapFontSize: CGFloat?
        var lastIsDark: Bool?
        /// This editor's own undo history. The window's would outlive the
        /// text it was recorded against, as files are switched or reloaded.
        let undoManager = UndoManager()
        private var rehighlightTask: Task<Void, Never>?
        private var highlightTask: Task<Void, Never>?
        private var highlightGeneration: Int = 0

        var presentation: GitDiffPresentation?
        var hunks: [DiffHunk] = []
        var reference: GitDiffReference?
        var hunkTarget: HunkTarget?
        var onReload: (() async -> Void)?
        private var newLineToHunkIndex: [Int: Int] = [:]
        private var oldLineToHunkIndex: [Int: Int] = [:]
        private var scrollObserver: NSObjectProtocol?

        init(parent: CodeTextEditor) {
            self.parent = parent
        }

        deinit {
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
            rehighlightTask?.cancel()
            highlightTask?.cancel()
        }

        /// Paints `source` as plain monospaced text immediately, then kicks
        /// off an off-main syntax-highlighting pass. When the pass finishes,
        /// the result is applied to the text view only if no newer highlight
        /// has been requested in the meantime (generation match).
        func applyHighlight(
            source: String,
            fileExtension: String,
            fontSize: CGFloat,
            isDark: Bool,
            preserveSelection: Bool,
            preserveScroll: Bool = false,
            postProcess: (@MainActor (EditorTextView, NSTextStorage) -> Void)? = nil
        ) {
            guard let textView, let storage = textView.textStorage else { return }

            let ranges = preserveSelection ? textView.selectedRanges : nil
            let scrollOrigin = preserveScroll ? scrollView?.contentView.bounds.origin : nil
            // Undoing typing done before the text was replaced from outside
            // (another file, a reload from disk) would address ranges that no
            // longer exist: AppKit throws NSRangeException, or edits the wrong text.
            if storage.string != source {
                undoManager.removeAllActions()
                // The next keystroke starts a new undo action rather than
                // joining the one just discarded.
                textView.breakUndoCoalescing()
            }
            storage.setAttributedString(SyntaxHighlighter.plain(source, fontSize: fontSize))
            if let ranges {
                textView.setSelectedRanges(ranges, affinity: .downstream, stillSelecting: false)
            }
            if let scrollOrigin { restoreScrollOrigin(scrollOrigin) }
            postProcess?(textView, storage)

            highlightTask?.cancel()
            highlightGeneration &+= 1
            let gen = highlightGeneration

            highlightTask = Task { [weak self] in
                let attr = await SyntaxHighlighter.highlightAsync(
                    source,
                    fileExtension: fileExtension,
                    fontSize: fontSize,
                    isDark: isDark
                )
                guard !Task.isCancelled, let self, gen == self.highlightGeneration else { return }
                guard let textView = self.textView, let storage = textView.textStorage else { return }
                // Typing since the pass began has changed the text: putting the
                // highlighted original back would drop those edits from the
                // view while undo still holds them. The keystroke's own
                // re-highlight colours the new text instead.
                guard storage.string == attr.string else { return }
                let preservedRanges = preserveSelection ? textView.selectedRanges : nil
                let preservedOrigin = preserveScroll ? self.scrollView?.contentView.bounds.origin : nil
                storage.setAttributedString(attr)
                if let preservedRanges {
                    textView.setSelectedRanges(preservedRanges, affinity: .downstream, stillSelecting: false)
                }
                if let preservedOrigin { self.restoreScrollOrigin(preservedOrigin) }
                postProcess?(textView, storage)
                if let pending = self.pendingFindHighlight {
                    self.pendingFindHighlight = nil
                    textView.scrollToLineAndHighlight(
                        lineNumber: pending.lineNumber,
                        columnRange: pending.columnRange
                    )
                    self.parent.scrollAnchor?.onRequestsApplied?()
                } else if let topLine = self.pendingScrollToTopLine {
                    self.pendingScrollToTopLine = nil
                    textView.scrollLineToTop(topLine)
                    self.parent.scrollAnchor?.onRequestsApplied?()
                }
            }
        }

        /// Re-runs syntax highlighting and applies the result as an
        /// **attributes-only** change against the existing text storage. The
        /// caller must guarantee that `source` equals the current storage
        /// string (e.g. the rehighlight after a keystroke). Because text isn't
        /// replaced, AppKit doesn't push an undo entry and the user's
        /// selection/cursor stays put — fixing the cursor-jump-while-typing
        /// and the broken Cmd+Z behaviour caused by `setAttributedString`
        /// wiping the undo stack on every keystroke.
        func reapplyHighlightAttributes(
            source: String,
            fileExtension: String,
            fontSize: CGFloat,
            isDark: Bool,
            postProcess: (@MainActor (EditorTextView, NSTextStorage) -> Void)? = nil
        ) {
            guard let textView, let storage = textView.textStorage else { return }
            guard storage.string == source else { return }

            highlightTask?.cancel()
            highlightGeneration &+= 1
            let gen = highlightGeneration

            highlightTask = Task { [weak self] in
                let attr = await SyntaxHighlighter.highlightAsync(
                    source,
                    fileExtension: fileExtension,
                    fontSize: fontSize,
                    isDark: isDark
                )
                guard !Task.isCancelled, let self, gen == self.highlightGeneration else { return }
                guard let textView = self.textView, let storage = textView.textStorage else { return }
                guard storage.string == attr.string else { return }

                let fullRange = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                storage.setAttributes([:], range: fullRange)
                attr.enumerateAttributes(in: NSRange(location: 0, length: attr.length), options: []) { attrs, range, _ in
                    storage.setAttributes(attrs, range: range)
                }
                storage.endEditing()
                postProcess?(textView, storage)
            }
        }

        /// Re-applies a saved scroll origin (clamped to the document) and
        /// syncs the minimap. Used after `setAttributedString` replaces the
        /// text storage, which would otherwise let AppKit reset scroll to top.
        func restoreScrollOrigin(_ origin: NSPoint) {
            guard let scrollView else { return }
            let clipView = scrollView.contentView
            // Force layout so documentView.frame reflects the new content
            // before we ask NSClipView to clamp.
            if let textView,
               let layoutManager = textView.layoutManager,
               let textContainer = textView.textContainer {
                layoutManager.ensureLayout(for: textContainer)
            }
            let target = NSRect(origin: origin, size: clipView.bounds.size)
            let constrained = clipView.constrainBoundsRect(target)
            clipView.setBoundsOrigin(constrained.origin)
            scrollView.reflectScrolledClipView(clipView)
            minimap?.updateViewport(from: scrollView)
        }

        func installScrollObserver(name: NSNotification.Name, object: Any?) {
            if let scrollObserver {
                NotificationCenter.default.removeObserver(scrollObserver)
            }
            scrollObserver = NotificationCenter.default.addObserver(
                forName: name,
                object: object,
                queue: .main
            ) { [weak self] _ in
                guard let self, let scrollView = self.scrollView else { return }
                self.minimap?.updateViewport(from: scrollView)
                self.parent.column?.link.didScroll(scrollView)
            }
        }

        func updateMinimapMarkers(gutterDiff: GutterDiffResult, text: String) {
            guard let minimap else { return }
            minimap.totalLines = max(text.components(separatedBy: "\n").count, 1)
            minimap.setMarkers(gutterDiff.markers.mapValues(\.color))
            if let scrollView {
                minimap.updateViewport(from: scrollView)
            }
        }

        func updateMinimapMarkers(lineKinds: [Int: GitDiffLineKind], text: String) {
            guard let minimap else { return }
            minimap.totalLines = max(text.components(separatedBy: "\n").count, 1)
            minimap.setMarkers(lineKinds.mapValues(\.color))
            if let scrollView {
                minimap.updateViewport(from: scrollView)
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            guard let textBinding = parent.text else { return }

            // Hold isEditing across the binding write AND the SwiftUI update
            // pass it triggers. Without this, `updateMode` runs while the
            // flag is already false and re-enters `applyHighlight` (line ~479)
            // for text that just changed, doing a full setAttributedString and
            // resetting cursor/selection. Clearing on the next runloop tick
            // keeps the guard active for the entire SwiftUI round-trip.
            isEditing = true
            textBinding.wrappedValue = textView.string
            Task { @MainActor [weak self] in
                self?.isEditing = false
            }

            // A highlight pass still running is for text that's now gone,
            // and so is the place it was going to scroll to once done.
            highlightTask?.cancel()
            highlightGeneration &+= 1
            pendingFindHighlight = nil
            pendingScrollToTopLine = nil
            rehighlightTask?.cancel()
            rehighlightTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, let editorTextView = self.textView else { return }
                self.reapplyHighlightAttributes(
                    source: editorTextView.string,
                    fileExtension: self.parent.fileExtension,
                    fontSize: editorTextView.editorFontSize,
                    isDark: editorTextView.isDarkAppearance,
                    postProcess: { textView, _ in
                        textView.recomputeFolding()
                        textView.applyFoldAttributes()
                    }
                )
            }
        }

        /// New-file line number at the top of the diff viewport, for handing
        /// off to the editor. The diff shows removed lines (no new-file number)
        /// and context/added lines; if the topmost line is a removed one we
        /// resolve to the next line that does carry a new-file number — i.e.
        /// what visually follows it in the new file.
        func topNewFileLine() -> Int? {
            guard let textView, let presentation else { return nil }
            guard let renderLine = textView.topVisibleLine() else { return nil }
            let maxLine = presentation.lineNumbers.keys.max() ?? renderLine

            var line = renderLine
            while line <= maxLine {
                if let new = presentation.lineNumbers[line]?.new { return new }
                line += 1
            }
            line = renderLine
            while line >= 1 {
                if let new = presentation.lineNumbers[line]?.new { return new }
                line -= 1
            }
            return nil
        }

        func buildHunkLookup() {
            newLineToHunkIndex.removeAll()
            oldLineToHunkIndex.removeAll()

            for (index, hunk) in hunks.enumerated() {
                for line in hunk.lines where line.kind != nil {
                    if let newLineNumber = line.newLineNumber {
                        newLineToHunkIndex[newLineNumber] = index
                    }
                    if let oldLineNumber = line.oldLineNumber {
                        oldLineToHunkIndex[oldLineNumber] = index
                    }
                }
            }
        }

        func handleGutterClick(renderLine: Int, at point: NSPoint) {
            guard let textView, let presentation, let reference else { return }
            guard presentation.lineKinds[renderLine] != nil else { return }

            let lineNumbers = presentation.lineNumbers[renderLine]
            var hunkIndex: Int?
            if let newLineNumber = lineNumbers?.new {
                hunkIndex = newLineToHunkIndex[newLineNumber]
            }
            if hunkIndex == nil, let oldLineNumber = lineNumbers?.old {
                hunkIndex = oldLineToHunkIndex[oldLineNumber]
            }

            guard let hunkIndex, hunkIndex < hunks.count else { return }

            showContextMenu(for: hunks[hunkIndex], reference: reference, at: point, in: textView)
        }

        private func showContextMenu(for hunk: DiffHunk, reference: GitDiffReference, at point: NSPoint, in view: NSView) {
            let menu = NSMenu()

            switch reference.stage {
            case .unstaged:
                let stageItem = NSMenuItem(title: "Stage Hunk", action: #selector(menuStageHunk(_:)), keyEquivalent: "")
                stageItem.target = self
                stageItem.representedObject = hunk
                menu.addItem(stageItem)

                menu.addItem(.separator())

                let discardItem = NSMenuItem(title: "Discard Hunk", action: #selector(menuDiscardHunk(_:)), keyEquivalent: "")
                discardItem.target = self
                discardItem.representedObject = hunk
                menu.addItem(discardItem)

            case .staged:
                let unstageItem = NSMenuItem(title: "Unstage Hunk", action: #selector(menuUnstageHunk(_:)), keyEquivalent: "")
                unstageItem.target = self
                unstageItem.representedObject = hunk
                menu.addItem(unstageItem)

            case .commit, .comparison:
                return
            }

            menu.popUp(positioning: nil, at: point, in: view)
        }

        @objc private func menuStageHunk(_ sender: NSMenuItem) {
            guard let hunk = sender.representedObject as? DiffHunk else { return }
            applyHunk(hunk, reverse: false, cached: true)
        }

        @objc private func menuUnstageHunk(_ sender: NSMenuItem) {
            guard let hunk = sender.representedObject as? DiffHunk else { return }
            applyHunk(hunk, reverse: true, cached: true)
        }

        @objc private func menuDiscardHunk(_ sender: NSMenuItem) {
            guard let hunk = sender.representedObject as? DiffHunk else { return }
            applyHunk(hunk, reverse: true, cached: false)
        }

        private func applyHunk(_ hunk: DiffHunk, reverse: Bool, cached: Bool) {
            guard let hunkTarget else { return }
            Task {
                do {
                    try await hunkTarget.apply(hunk.patchText, reverse: reverse, cached: cached)
                    await onReload?()
                } catch {
                    await DiffPopoverPresenter.showError("Apply failed: \(error.localizedDescription)")
                }
            }
        }
    }
}

extension View {
    /// Lays an editor out under the toolbar and the chat area's tab strip,
    /// as the chat's timeline is: its text starts below them and scrolls up
    /// under them.
    func underBars() -> some View {
        modifier(UnderBars())
    }
}

/// How far the bars reach over an editor laid out under them: from where it
/// starts to where the safe area does, which a geometry reader that ignores
/// the safe area reports as none.
private struct UnderBars: ViewModifier {
    @State private var top: CGFloat = 0
    @State private var barsEnd: CGFloat = 0

    func body(content: Content) -> some View {
        ZStack {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { barsEnd = $0 }
            content
                .environment(\.editorTopInset, max(barsEnd - top, 0))
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
                .ignoresSafeArea(.container, edges: .top)
        }
    }
}
