import SwiftUI

/// The part of the composer bar a subview plays, which places it.
nonisolated enum ComposerBarPart {
    /// The field's glass, which grows into the panel holding everything.
    case panel
    case attach
    case cancelEdit
    case editor
    case dictation
    /// The circle after the field at rest: Send, or Stop while the agent works.
    case action
    /// The permission-mode menu, after the attachment button.
    case permissions
    /// The model menu, before dictation.
    case model
    /// An empty stand-in where the editor sits at rest, in either state,
    /// which measures how long a line the inline field holds.
    case inlineProbe
}

private nonisolated struct ComposerBarPartKey: LayoutValueKey {
    static let defaultValue = ComposerBarPart.panel
}

extension View {
    func composerBarPart(_ part: ComposerBarPart) -> some View {
        layoutValue(key: ComposerBarPartKey.self, value: part)
    }
}

/// Lays out the composer bar in either of its states, so moving between
/// them animates every part from one place to the other.
///
/// At rest it's the bottom bar it replaced: the attachment button's circle,
/// then the field's capsule with the dictation button inside its end, and
/// a Send or Stop circle. Expanded, the field's
/// glass is one panel across the width: the editor on top, over a row with
/// the attachment button at its leading end and dictation and Send at its
/// trailing end.
///
/// Expanded, its row also holds the permission-mode menu after the
/// attachment button and the model menu before dictation. On Mac and iPad
/// the field at rest also holds a compact model menu before dictation.
struct ComposerBarLayout: Layout {
    var isExpanded: Bool
    /// The draft, which the expanded editor grows to fit.
    var draft: String
    /// Whether the field at rest holds the model menu.
    var showsInlineModelMenu: Bool
    /// Where the folded circle sits from the bar's bottom corner on the
    /// side it folds to: in from that side, and up by the bottom padding
    /// the Mac's bar keeps below its field.
    static let collapsedCircleSideMargin = restingMargin
    static let collapsedCircleBottomMargin = expandedMargin
    /// The end the bar is folded to, in one circle as tall as the field at
    /// rest, where the container melts its glass into a single drop; nil
    /// while it isn't. The editor and menus stay where they are, out of sight.
    var collapsedEdge: HorizontalEdge?

    /// The system bottom bar's metrics, which the composer at rest matches.
    static let rowHeight: CGFloat = 48
    /// The field at rest, and the circles beside it. The Mac's inline bar
    /// keeps the sizes of its earlier desktop composer: a 34pt field
    /// between 30pt circles.
    #if os(macOS)
    static let restingRowHeight: CGFloat = 34
    static let restingButtonSize: CGFloat = 30
    #else
    static let restingRowHeight: CGFloat = rowHeight
    static let restingButtonSize: CGFloat = rowHeight
    #endif
    static let menuControlSize: CGFloat = 44
    #if os(macOS)
    /// The Mac's inline bar keeps its earlier desktop composer's spacing.
    static let restingMargin: CGFloat = 10
    static let restingSpacing: CGFloat = 8
    #else
    static let restingMargin: CGFloat = 28
    static let restingSpacing: CGFloat = 12
    #endif
    /// Expanded, the panel nearly reaches the edges, as a focused search
    /// field does. On iPhone and iPad its corners stay concentric with the
    /// row's buttons.
    #if os(macOS)
    static let expandedMargin: CGFloat = 12
    #else
    static let expandedMargin: CGFloat = 8
    #endif
    #if os(macOS)
    /// The Mac's panel keeps the tighter corners of a grown Messages field.
    static let cornerRadius: CGFloat = 18
    #else
    static let cornerRadius: CGFloat = rowHeight / 2
    #endif
    /// The inline model menu, inside the field before dictation.
    #if os(macOS)
    static let inlineMenuSize: CGFloat = 28
    #else
    static let inlineMenuSize: CGFloat = menuControlSize
    #endif
    /// Between the field's end and the dictation button inside it.
    private static let dictationInset: CGFloat = 4
    /// Between the row's menus and the buttons beside them.
    static let menuSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 402
        guard isExpanded else { return CGSize(width: width, height: Self.restingRowHeight) }
        return CGSize(width: width, height: editorHeight(in: width) + Self.rowHeight
                      + (menusNeedOwnRow(in: width, subviews: subviews) ? Self.rowHeight : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var frames = isExpanded ? expandedFrames(in: bounds, subviews: subviews) : restingFrames(in: bounds, subviews: subviews)
        if let collapsedEdge { collapse(&frames, in: bounds, to: collapsedEdge) }
        for subview in subviews {
            let frame = frames[subview[ComposerBarPartKey.self]] ?? .zero
            subview.place(at: frame.origin, anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func has(_ part: ComposerBarPart, in subviews: Subviews) -> Bool {
        subviews.contains { $0[ComposerBarPartKey.self] == part }
    }

    private func size(of part: ComposerBarPart, in subviews: Subviews) -> CGSize {
        subviews.first { $0[ComposerBarPartKey.self] == part }?.sizeThatFits(.unspecified) ?? .zero
    }

    /// A part's ideal size, narrowed to `width` if it's wider.
    private func fitted(_ part: ComposerBarPart, width: CGFloat, in subviews: Subviews) -> CGSize {
        guard let subview = subviews.first(where: { $0[ComposerBarPartKey.self] == part }) else { return .zero }
        let ideal = subview.sizeThatFits(.unspecified)
        guard ideal.width > width else { return ideal }
        return subview.sizeThatFits(ProposedViewSize(width: width, height: ideal.height))
    }

    private func editorHeight(in width: CGFloat) -> CGFloat {
        let panelWidth = width - Self.expandedMargin * 2
        // SwiftUI also asks for the composer's size with no width at all,
        // where measuring would wrap the whole draft a letter a line.
        guard panelWidth > ComposerEditor.horizontalInset * 2 else { return 0 }
        return ComposerEditor.expandedHeight(of: draft, width: panelWidth, maximumLines: ComposerTextView.maximumLines)
    }

    /// At narrow iPad widths, editing can add enough controls to need a
    /// second row. Keep every menu reachable instead of overlapping them.
    private func menusNeedOwnRow(in width: CGFloat, subviews: Subviews) -> Bool {
        #if os(iOS)
        let parts: [ComposerBarPart] = [.permissions, .model]
        let menus = parts.reduce(CGFloat.zero) { $0 + size(of: $1, in: subviews).width }
        guard menus > 0 else { return false }
        let buttons = (has(.attach, in: subviews) ? Self.rowHeight : 0)
            + (has(.cancelEdit, in: subviews) ? Self.rowHeight : 0)
            + Self.rowHeight + size(of: .dictation, in: subviews).width
        return menus + buttons + Self.menuSpacing * 4 > width - Self.expandedMargin * 2
        #else
        return false
        #endif
    }

    private func restingFrames(in bounds: CGRect, subviews: Subviews) -> [ComposerBarPart: CGRect] {
        let row = Self.restingRowHeight
        let y = bounds.maxY - row
        var frames: [ComposerBarPart: CGRect] = [:]
        var leading = bounds.minX + Self.restingMargin
        var trailing = bounds.maxX - Self.restingMargin

        let button = Self.restingButtonSize
        let buttonY = y + (row - button) / 2
        frames[.attach] = CGRect(x: leading, y: buttonY, width: button, height: button)
        if has(.attach, in: subviews) { leading += button + Self.restingSpacing }
        if has(.cancelEdit, in: subviews) {
            frames[.cancelEdit] = CGRect(x: leading, y: buttonY, width: button, height: button)
            leading += button + Self.restingSpacing
        }
        if has(.action, in: subviews) {
            frames[.action] = CGRect(x: trailing - button, y: buttonY, width: button, height: button)
            trailing -= button + Self.restingSpacing
        }
        frames[.panel] = CGRect(x: leading, y: y, width: max(trailing - leading, 0), height: row)

        var editorEnd = trailing
        let dictation = size(of: .dictation, in: subviews)
        if has(.dictation, in: subviews) {
            let x = trailing - Self.dictationInset - dictation.width
            frames[.dictation] = CGRect(x: x, y: y + (row - dictation.height) / 2, width: dictation.width, height: dictation.height)
            editorEnd = x
        }
        if showsInlineModelMenu, has(.model, in: subviews) {
            // The menu ends the part. Any hidden context ring before it
            // lies over the editor's end, without taking its room.
            let model = size(of: .model, in: subviews)
            let end = editorEnd - (has(.dictation, in: subviews) ? 0 : Self.dictationInset)
            frames[.model] = CGRect(x: end - model.width, y: y + (row - model.height) / 2, width: model.width, height: model.height)
            editorEnd = end - Self.inlineMenuSize
        }
        frames[.editor] = CGRect(x: leading, y: y, width: max(editorEnd - leading, 0), height: row)
        frames[.inlineProbe] = frames[.editor]
        // Hidden menus keep real positions in the bottom row, so expanding
        // never animates them from the layout's origin.
        frames.merge(menuFrames(in: bounds, subviews: subviews)) { resting, _ in resting }
        return frames
    }

    /// The glass parts in the circle at the resting field's end it folds
    /// to, the panel filling it and the buttons' circles centered in it.
    private func collapse(_ frames: inout [ComposerBarPart: CGRect], in bounds: CGRect, to edge: HorizontalEdge) {
        let row = Self.restingRowHeight
        let x = edge == .leading ? bounds.minX + Self.collapsedCircleSideMargin
            : bounds.maxX - Self.collapsedCircleSideMargin - row
        let circle = CGRect(x: x, y: bounds.maxY - row, width: row, height: row)
        let inset = (row - Self.restingButtonSize) / 2
        frames[.panel] = circle
        for part in [ComposerBarPart.attach, .cancelEdit, .action] {
            frames[part] = circle.insetBy(dx: inset, dy: inset)
        }
    }

    private func expandedFrames(in bounds: CGRect, subviews: Subviews) -> [ComposerBarPart: CGRect] {
        let row = Self.rowHeight
        let leading = bounds.minX + Self.expandedMargin
        let trailing = bounds.maxX - Self.expandedMargin
        let editorHeight = editorHeight(in: bounds.width)
        let separateMenus = menusNeedOwnRow(in: bounds.width, subviews: subviews)
        let menuHeight = separateMenus ? row : 0
        let top = bounds.maxY - row - menuHeight - editorHeight
        let rowY = bounds.maxY - row
        var frames: [ComposerBarPart: CGRect] = [:]

        frames[.panel] = CGRect(x: leading, y: top, width: trailing - leading, height: editorHeight + menuHeight + row)
        frames[.editor] = CGRect(x: leading, y: top, width: trailing - leading, height: editorHeight)
        frames[.attach] = CGRect(x: leading, y: rowY, width: row, height: row)
        let cancelX = has(.attach, in: subviews) ? leading + row : leading
        frames[.cancelEdit] = CGRect(x: cancelX, y: rowY, width: row, height: row)

        let sendCell = trailing - row
        frames[.action] = CGRect(x: sendCell, y: rowY, width: row, height: row)
        let dictation = size(of: .dictation, in: subviews)
        let dictationX = sendCell - dictation.width
        frames[.dictation] = CGRect(x: dictationX, y: rowY + (row - dictation.height) / 2,
                                    width: dictation.width, height: dictation.height)

        frames.merge(menuFrames(in: bounds, subviews: subviews)) { _, menu in menu }
        frames[.inlineProbe] = restingFrames(in: bounds, subviews: subviews)[.inlineProbe]
        return frames
    }

    private func menuFrames(in bounds: CGRect, subviews: Subviews) -> [ComposerBarPart: CGRect] {
        let row = Self.rowHeight
        let leading = bounds.minX + Self.expandedMargin
        let trailing = bounds.maxX - Self.expandedMargin
        let rowY = bounds.maxY - row
        let sendCell = trailing - row
        let dictationX = sendCell - size(of: .dictation, in: subviews).width
        let separateMenus = menusNeedOwnRow(in: bounds.width, subviews: subviews)
        var frames: [ComposerBarPart: CGRect] = [:]

        // The menus take what they need from the room between the buttons,
        // the permission menu after the attachment and cancel buttons, and
        // the model at the trailing end.
        var menusStart = has(.attach, in: subviews) ? leading + row : leading + Self.menuSpacing * 2
        if has(.cancelEdit, in: subviews) { menusStart += row }
        if separateMenus { menusStart = leading + Self.menuSpacing * 2 }
        let menusEnd = separateMenus ? trailing - Self.menuSpacing * 2
            : (has(.dictation, in: subviews) ? dictationX : sendCell) - Self.menuSpacing
        let menuY = separateMenus ? rowY - row : rowY
        let room = max(menusEnd - menusStart, 0)
        let model = fitted(.model, width: room, in: subviews)
        frames[.model] = CGRect(x: menusEnd - model.width, y: menuY + (row - model.height) / 2,
                                width: model.width, height: model.height)
        let permissions = fitted(.permissions, width: max(room - model.width - Self.menuSpacing * 2, 0), in: subviews)
        frames[.permissions] = CGRect(x: menusStart, y: menuY + (row - permissions.height) / 2,
                                      width: permissions.width, height: permissions.height)
        return frames
    }
}
