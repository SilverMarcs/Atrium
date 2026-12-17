import AppKit

final class EditorMinimap: NSView {
    var width: CGFloat = 20
    var onScrollToFraction: ((CGFloat) -> Void)?

    // Viewport fraction (0–1)
    var viewportStart: CGFloat = 0
    var viewportEnd: CGFloat = 0.1

    override var isFlipped: Bool { true }

    func updateViewport(from scrollView: NSScrollView) {
        guard let documentView = scrollView.documentView else { return }
        let totalHeight = documentView.frame.height
        guard totalHeight > 0 else { return }
        // Only what's below the bars the editor scrolls under is in view.
        var visible = scrollView.contentView.bounds
        visible.origin.y += scrollView.contentInsets.top
        visible.size.height -= scrollView.contentInsets.top
        viewportStart = max(visible.origin.y / totalHeight, 0)
        viewportEnd = min((visible.origin.y + visible.height) / totalHeight, 1)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let height = bounds.height
        guard height > 0 else { return }

        // Viewport indicator
        let vpY = viewportStart * height
        let vpH = max((viewportEnd - viewportStart) * height, 4)
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSRect(x: 0, y: vpY, width: bounds.width, height: vpH).fill()

        NSColor.labelColor.withAlphaComponent(0.1).setStroke()
        let border = NSBezierPath()
        border.move(to: NSPoint(x: 0, y: vpY))
        border.line(to: NSPoint(x: bounds.width, y: vpY))
        border.move(to: NSPoint(x: 0, y: vpY + vpH))
        border.line(to: NSPoint(x: bounds.width, y: vpY + vpH))
        border.lineWidth = 0.5
        border.stroke()
    }

    override func mouseDown(with event: NSEvent) { handleClick(event) }
    override func mouseDragged(with event: NSEvent) { handleClick(event) }

    private func handleClick(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let fraction = max(0, min(point.y / bounds.height, 1))
        onScrollToFraction?(fraction)
    }
}
