import AppKit
import SwiftUI

/// The simulator at the tab's zoom: fitted to the room there is, at actual
/// size, or bigger or smaller, scrolling when it's bigger than the tab.
/// Zooming animates when the change does.
struct SimulatorZoomView: NSViewRepresentable {
    let tab: SimulatorTab
    let session: SimulatorSession
    let showsBezel: Bool
    // What the view's size depends on, as values, so SwiftUI sizes it again when they change.
    private let zoom: SimulatorTab.Zoom
    private let showsInnerScreen: Bool
    private let screenTurns: Int
    private let isBooted: Bool
    private let androidSize: CGSize?

    init(tab: SimulatorTab, session: SimulatorSession, showsBezel: Bool) {
        self.tab = tab
        self.session = session
        self.showsBezel = showsBezel
        zoom = tab.zoom
        showsInnerScreen = session.showsInnerScreen
        screenTurns = session.screenTurns
        isBooted = session.isBooted
        androidSize = session.android?.pointSize
    }

    func makeNSView(context: Context) -> SimulatorScrollView {
        let view = SimulatorScrollView()
        view.onScale = { [weak tab] in tab?.shownScale = $0 }
        view.onUserZoom = { [weak tab] in tab?.zoom = .scale($0) }
        return view
    }

    func updateNSView(_ view: SimulatorScrollView, context: Context) {
        let display = view.display
        display.tab = tab
        display.session = session
        display.showsBezel = showsBezel
        display.showsInnerScreen = showsInnerScreen
        display.androidSize = androidSize
        display.isBooted = isBooted
        display.quarterTurns = screenTurns
        view.update(deviceSize: display.deviceSize, zoom: zoom, animated: context.transaction.animation != nil)
    }

    /// Takes the width offered, and only the height the device shows at,
    /// so what's laid out below sits right under it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: SimulatorScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        let room = CGSize(width: width, height: height)
        return CGSize(width: width, height: min(view.display.frame.height * view.scale(for: zoom, in: room), height))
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
        magnify(to: scale(for: zoom, in: contentSize), animated: animated && !resized)
    }

    override func layout() {
        super.layout()
        // A fitted device follows the tab's size; left alone while it's
        // already zooming there, as when the tab resizes to the zoom it's going to.
        guard zoom == .fit else { return }
        let scale = scale(for: .fit, in: contentSize)
        if abs(target - scale) > 0.0005 { magnify(to: scale, animated: false) }
    }

    /// How big the device shows at a zoom, in a room that size.
    func scale(for zoom: SimulatorTab.Zoom, in room: CGSize) -> CGFloat {
        switch zoom {
        case .scale(let scale):
            return scale
        case .fit:
            let device = display.frame.size
            guard device.width > 0, device.height > 0, room.width > 0, room.height > 0 else { return 1 }
            return SimulatorTab.scales.clamp(min(room.width / device.width, room.height / device.height))
        }
    }

    /// The magnification the view is at or zooming to.
    private var target: CGFloat = 1

    private func magnify(to scale: CGFloat, animated: Bool) {
        target = scale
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
        target = magnification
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
