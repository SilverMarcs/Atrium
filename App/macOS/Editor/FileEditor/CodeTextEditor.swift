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

/// Bridges an editor's scroll position to its tab, which gets each file back
/// to where it was when the tab shows again, as only the tab shown has its
/// editor.
final class EditorScrollAnchor {
    /// The editor applied the tab's line to scroll to.
    var onRequestsApplied: (() -> Void)?
    /// The line at the top of each file as its editor went away.
    private var topLines: [URL: Int] = [:]

    func leave(_ url: URL, topLine: Int?) {
        topLines[url] = topLine
    }

    func takeTopLine(of url: URL) -> Int? {
        topLines.removeValue(forKey: url)
    }
}

struct CodeTextEditor: NSViewRepresentable {
    private let text: Binding<String>
    private let documentID: URL
    let fileExtension: String
    private let gutterDiff: GutterDiffResult
    private let isEditable: Bool
    /// Where the gutter's hunks are staged, unstaged or discarded.
    private let hunkTarget: HunkTarget?
    private let onReloadFromDisk: (() async -> Void)?
    private let onSave: (() -> Void)?
    /// Line to pin to the top once the file finishes loading.
    private let scrollToTopLine: Int?
    /// Where the editor's tab keeps its scroll position.
    private let scrollAnchor: EditorScrollAnchor?
    @Environment(\.editorFontSize) private var fontSize
    @Environment(\.editorTopInset) private var topInset
    @Environment(\.editorBottomInset) private var bottomInset
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("editorWrapLines") private var wrapLines: Bool = true

    private var isDark: Bool { colorScheme == .dark }
    private var minimapWidth: CGFloat { EditorTextViewConstants.minimapWidth }

    init(
        text: Binding<String>,
        documentID: URL,
        fileExtension: String,
        isEditable: Bool,
        gutterDiff: GutterDiffResult,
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
        self.gutterDiff = gutterDiff
        self.hunkTarget = hunkTarget
        self.onReloadFromDisk = onReloadFromDisk
        self.onSave = onSave
        self.scrollToTopLine = scrollToLine
        self.scrollAnchor = scrollAnchor
    }

    /// Keeps where the file was scrolled to, for when its tab shows again.
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        // An editor gone before it laid anything out has no place to keep.
        guard coordinator.didConfigure else { return }
        coordinator.parent.scrollAnchor?.leave(coordinator.parent.documentID, topLine: coordinator.textView?.topVisibleLine())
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
        context.coordinator.installScrollObserver(
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        // Don't call configure here. Loading the file's text in makeNSView
        // means setAttributedString runs against a textContainer that hasn't
        // been sized yet (scrollView.frame is still .zero until updateNSView
        // runs), so the initial layout passes use an unbounded container width.
        // Once updateNSView later runs applyWrapping, invalidateLayout marks
        // the glyphs dirty but the wide cached layout sticks until something
        // forces a fresh setAttributedString — which is why typing any
        // character (the rehighlight path) made the gutter cut-off go away.
        // Defer configure to updateNSView so text is laid out exactly once,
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
    /// `didConfigure` is already set, also drive `update` for any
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
        let insets = NSEdgeInsets(top: topInset, left: 0, bottom: bottomInset, right: minimapWidth)
        if let scrollView = coordinator.scrollView,
           scrollView.contentInsets.top != insets.top || scrollView.contentInsets.bottom != insets.bottom
            || scrollView.contentInsets.right != insets.right {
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
        // negative containerWidth (e.g. 16 - 96 = -80) and configure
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

        if !coordinator.didConfigure, geometryUsable {
            coordinator.didConfigure = true
            configure(textView: textView, minimap: minimap, coordinator: coordinator)
        } else if coordinator.didConfigure, fromSwiftUI {
            update(textView: textView, coordinator: coordinator)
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

        let stateChanged = coordinator.lastWrapLines != wrapLines
        let widthChanged = coordinator.lastWrapContentWidth != contentWidth
            || coordinator.lastWrapInset != textView.textContainerInset.width
            || coordinator.lastWrapFontSize != fontSize
        coordinator.lastWrapLines = wrapLines
        coordinator.lastWrapContentWidth = contentWidth
        coordinator.lastWrapInset = textView.textContainerInset.width
        coordinator.lastWrapFontSize = fontSize

        if wrapLines {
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
            if coordinator.didConfigure, textStorage.length > 0 {
                let preservedRanges = textView.selectedRanges
                let snapshot = NSAttributedString(attributedString: textStorage)
                textStorage.setAttributedString(snapshot)
                textView.setSelectedRanges(preservedRanges, affinity: .downstream, stillSelecting: false)
            }

            layoutManager.ensureLayout(for: textContainer)
            textView.needsLayout = true
            textView.needsDisplay = true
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
        // (in updateNSView, before configure runs) computes the correct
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
        let lineCount = text.wrappedValue.utf8.count { $0 == UInt8(ascii: "\n") } + 1
        textView.lineNumberDigits = String(lineCount).count
        let width = textView.gutterWidth
        if textView.textContainerInset.width != width {
            textView.textContainerInset = NSSize(width: width, height: 4)
        }
    }

    private func configure(textView: EditorTextView, minimap: EditorMinimap, coordinator: Coordinator) {
        textView.isEditable = isEditable
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.delegate = coordinator
        textView.gutterDiff = gutterDiff
        textView.hunkTarget = hunkTarget
        textView.gutterDiffReloadHandler = onReloadFromDisk
        textView.saveHandler = onSave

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

        coordinator.updateMinimapMarkers(gutterDiff: gutterDiff, text: textView.string)

        if let line = scrollToTopLine ?? scrollAnchor?.takeTopLine(of: documentID) {
            // finalizeInitialLayout below resets scroll to the top, and
            // the async highlight pass re-applies the storage — so apply
            // the scroll once both are done, not now.
            coordinator.pendingScrollToTopLine = line
        }

        // Seed the bookkeeping that update compares against, so the
        // first update after any text edit doesn't incorrectly see
        // documentChanged/colorSchemeChanged as true and reset the
        // cursor to position 0 + scroll to top.
        coordinator.lastDocumentID = documentID
        coordinator.lastIsDark = isDark

        finalizeInitialLayout(textView: textView, coordinator: coordinator)

        minimap.totalLines = max(textView.string.components(separatedBy: "\n").count, 1)
    }

    /// Forces a fresh layout pass on the text view's contents and resets the
    /// scroll origin to the top-left. Call once after the very first
    /// setAttributedString in `configure`. Without this, the initial paint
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

    private func update(textView: EditorTextView, coordinator: Coordinator) {
        let colorSchemeChanged = coordinator.lastIsDark != isDark
        let documentChanged = coordinator.lastDocumentID != documentID

        textView.isEditable = isEditable
        textView.gutterDiff = gutterDiff
        textView.hunkTarget = hunkTarget
        textView.gutterDiffReloadHandler = onReloadFromDisk
        textView.saveHandler = onSave

        coordinator.updateMinimapMarkers(gutterDiff: gutterDiff, text: textView.string)

        let willApplyHighlight = !coordinator.isEditing &&
            (textView.string != text.wrappedValue || colorSchemeChanged || documentChanged)

        if willApplyHighlight {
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

        if documentChanged {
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

        coordinator.lastDocumentID = documentID
        coordinator.lastIsDark = isDark
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeTextEditor
        weak var textView: EditorTextView?
        weak var scrollView: NSScrollView?
        weak var minimap: EditorMinimap?
        var isEditing = false
        var didConfigure = false
        var pendingScrollToTopLine: Int?
        var lastDocumentID: URL?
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
                if let topLine = self.pendingScrollToTopLine {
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

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let textBinding = parent.text

            // Hold isEditing across the binding write AND the SwiftUI update
            // pass it triggers. Without this, `update` runs while the
            // flag is already false and re-enters `applyHighlight`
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
    }
}

extension View {
    /// Lays an editor out under the toolbar and the chat area's tab strip,
    /// as the chat's timeline is: its text starts below them and scrolls up
    /// under them. Likewise at the bottom, under the chat's button or
    /// composer over an expanded tab: its text scrolls on past them.
    func underBars(_ edges: Edge.Set = [.top, .bottom]) -> some View {
        modifier(UnderBars(edges: edges))
    }
}

/// How far the bars reach over an editor laid out under them: from its
/// edges to the safe area's, which a geometry reader that ignores the safe
/// area reports as none.
private struct UnderBars: ViewModifier {
    let edges: Edge.Set
    @State private var frame: CGRect = .zero
    @State private var safeFrame: CGRect = .zero

    func body(content: Content) -> some View {
        ZStack {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { safeFrame = $0 }
            content
                .environment(\.editorTopInset, max(safeFrame.minY - frame.minY, 0))
                .environment(\.editorBottomInset, max(frame.maxY - safeFrame.maxY, 0))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                .ignoresSafeArea(.container, edges: edges)
        }
    }
}
