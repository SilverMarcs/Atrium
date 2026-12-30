import SwiftMarkdownView
import SwiftUI

extension View {
    func fadeReplyAppends(isLive: Bool) -> some View {
        background {
            if isLive {
                ReplyAppendFade().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct ReplyAppendFade: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !reduceMotion { TextObserver() }
    }
}

#if os(macOS)
private typealias NativeTextView = NSTextView
private struct TextObserver: NSViewRepresentable {
    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {}
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.disconnect() }
}
#else
private typealias NativeTextView = UITextView
private struct TextObserver: UIViewRepresentable {
    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ view: Observer, context: Context) {}
    static func dismantleUIView(_ view: Observer, coordinator: ()) { view.disconnect() }
}
#endif

/// Observe the rendered text. The source Markdown and its on-screen glyphs
/// have different offsets, and the renderer may finish after SwiftUI updates.
private final class Observer: PlatformView {
    private weak var textView: NativeTextView?
    private weak var maskLayer: CALayer?
    private var previous: [UInt16] = []
    private var hasEdit = false

    // Compare TextKit offsets directly. Swift String prefix matching can
    // repeatedly traverse the entire bridged text on the main thread.
    private func snapshot(_ storage: NSTextStorage) -> [UInt16] {
        var text = [UInt16](repeating: 0, count: storage.length)
        if !text.isEmpty {
            storage.mutableString.getCharacters(&text, range: NSRange(location: 0, length: storage.length))
        }
        return text
    }

    // The background can mount before the Markdown view has a frame.
    // Try again on layout until we can identify its text storage.
    private func observeOrFade() {
        guard let window else { return }
        if textView?.window !== window {
            disconnect()
            guard !bounds.isEmpty, let view = findTextView(),
                  let storage = (view.layoutManager as? MarkdownLayoutManager)?.textStorage else { return }
            textView = view
            previous = snapshot(storage)
            NotificationCenter.default.addObserver(self, selector: #selector(edited),
                name: NSTextStorage.didProcessEditingNotification, object: storage)
        } else if hasEdit {
            hasEdit = false
            fadeAppend()
        }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        clearMask()
        textView = nil
        previous = []
        hasEdit = false
    }

    // SwiftMarkdownView owns the native text view. Only match the Markdown
    // layout manager covering this background, never a neighboring reply.
    private func findTextView() -> NativeTextView? {
        func find(in view: PlatformView) -> NativeTextView? {
            let rect = view.convert(view.bounds, to: self)
            guard rect.contains(CGPoint(x: bounds.midX, y: bounds.midY)) else { return nil }
            if let text = view as? NativeTextView, abs(rect.minY) < 1, abs(rect.minX) < 1,
               text.layoutManager is MarkdownLayoutManager { return text }
            for child in view.subviews {
                if let text = find(in: child) { return text }
            }
            return nil
        }
        var ancestor = superview
        while let view = ancestor {
            if let text = find(in: view) { return text }
            #if os(macOS)
            if view is NSScrollView { break }
            #else
            if view is UIScrollView { break }
            #endif
            ancestor = view.superview
        }
        return nil
    }

    @objc private func edited(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        hasEdit = true
        // Resolve glyphs after TextKit processes the edit, but before this
        // frame is displayed. Dispatching to the next run loop can flash
        // the new words at full opacity for one frame.
        #if os(macOS)
        needsLayout = true
        #else
        setNeedsLayout()
        #endif
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { disconnect() } else { needsLayout = true }
    }

    override func layout() {
        super.layout()
        observeOrFade()
    }
    #else
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { disconnect() } else { setNeedsLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        observeOrFade()
    }
    #endif

    private func fadeAppend() {
        guard let view = textView, view.window != nil,
              let layout = view.layoutManager as? MarkdownLayoutManager,
              let storage = layout.textStorage, let container = layout.textContainers.first else { return }
        let text = snapshot(storage)
        guard previous != text else { return }
        clearMask()
        defer { previous = text }
        let start = previous.count
        guard start > 0, storage.length > start, text.starts(with: previous),
              let layer = view.layer as CALayer?, layer.mask == nil else { return }
        let range = NSRange(location: start, length: storage.length - start)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let path = CGMutablePath()
        // The view can still have the previous height until the timeline lays out.
        let area = layer.bounds.union(layout.usedRect(for: container)).insetBy(dx: -8, dy: -8)
        path.addRect(area)
        layout.enumerateEnclosingRects(forGlyphRange: glyphs,
            withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            path.addRect(rect)
        }
        // Cut the new glyphs out of an otherwise opaque mask. Only these
        // holes see the layer fading up behind them. TextKit stays selectable.
        let mask = CAShapeLayer()
        mask.path = path
        mask.fillRule = .evenOdd
        let ink = CALayer()
        ink.frame = area
        ink.backgroundColor = PlatformColor.black.cgColor
        mask.addSublayer(ink)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.22
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak mask] in
            if self?.maskLayer === mask { self?.clearMask() }
        }
        ink.add(fade, forKey: "replyAppend")
        layer.mask = mask
        maskLayer = mask
        CATransaction.commit()
    }

    private func clearMask() {
        guard let maskLayer, let layer = textView?.layer as CALayer?, layer.mask === maskLayer else { return }
        layer.mask = nil
        self.maskLayer = nil
    }
}
