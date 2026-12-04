import AppKit
import SwiftUI

/// The simulator at the tab's zoom: fitted to the room there is, at actual
/// size, or bigger or smaller, scrolling when it's bigger than the tab.
/// Zooming animates when the change does.
struct SimulatorZoomView: NSViewRepresentable {
    let tab: SimulatorTab
    let session: SimulatorSession
    let showsBezel: Bool

    func makeNSView(context: Context) -> SimulatorScrollView {
        let view = SimulatorScrollView()
        view.onScale = { [weak tab] in tab?.shownScale = $0 }
        view.onUserZoom = { [weak tab] in tab?.zoom = .scale($0) }
        return view
    }

    func updateNSView(_ view: SimulatorScrollView, context: Context) {
        let display = view.display
        display.session = session
        display.showsBezel = showsBezel
        display.showsInnerScreen = session.showsInnerScreen
        display.isBooted = session.isBooted
        display.quarterTurns = session.screenTurns
        view.update(deviceSize: display.deviceSize, zoom: tab.zoom, animated: context.transaction.animation != nil)
    }
}

/// Scrolls and magnifies the display view, which draws the device at its
/// size in points: magnification 1 is actual size.
final class SimulatorScrollView: NSScrollView {
    let display = SimulatorDisplayView()
    /// How big the device shows now, as it changes.
    var onScale: ((CGFloat) -> Void)?
    /// The user pinched outside the screen to zoom.
    var onUserZoom: ((CGFloat) -> Void)?
    private var zoom = SimulatorTab.Zoom.fit

    init() {
        super.init(frame: .zero)
        contentView = CenteringClipView()
        documentView = display
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = SimulatorTab.scales.lowerBound
        maxMagnification = SimulatorTab.scales.upperBound
        NotificationCenter.default.addObserver(self, selector: #selector(liveMagnifyEnded),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(deviceSize: CGSize, zoom: SimulatorTab.Zoom, animated: Bool) {
        let resized = display.frame.size != deviceSize
        if resized { display.frame = CGRect(origin: .zero, size: deviceSize) }
        guard resized || zoom != self.zoom else { return }
        self.zoom = zoom
        magnify(to: scale(for: zoom), animated: animated && !resized)
    }

    override func layout() {
        super.layout()
        // A fitted device follows the tab's size.
        if zoom == .fit { magnify(to: scale(for: .fit), animated: false) }
    }

    private func scale(for zoom: SimulatorTab.Zoom) -> CGFloat {
        switch zoom {
        case .scale(let scale):
            return scale
        case .fit:
            let device = display.frame.size
            guard device.width > 0, device.height > 0, contentSize.width > 0, contentSize.height > 0 else { return 1 }
            return SimulatorTab.scales.clamp(min(contentSize.width / device.width, contentSize.height / device.height))
        }
    }

    private func magnify(to scale: CGFloat, animated: Bool) {
        guard abs(magnification - scale) > 0.0005 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().magnification = scale
            }
        } else {
            magnification = scale
        }
        onScale?(scale)
    }

    @objc private func liveMagnifyEnded() {
        zoom = .scale(magnification)
        onScale?(magnification)
        onUserZoom?(magnification)
    }
}

/// Keeps a document smaller than the view in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = (document.width - rect.width) / 2 }
        if rect.height > document.height { rect.origin.y = (document.height - rect.height) / 2 }
        return rect
    }
}
