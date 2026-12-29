import AppKit

/// The device drawn around a simulator's screen, from the host's
/// `SimulatorChrome`, in the device's points, upright.
final class SimulatorDrawing {
    struct Button {
        let frame: CGRect
        let image: NSImage
        let imageDown: NSImage?
        let press: SimulatorInputEvent.Button
        let onTop: Bool
    }

    let size: CGSize
    let body: CGRect
    let screen: CGRect
    let bodyImage: NSImage?
    let screenMask: NSImage?
    let screenCornerRadius: CGFloat
    let buttons: [Button]

    init(_ chrome: SimulatorChrome) {
        size = chrome.size
        body = chrome.body
        screen = chrome.screen
        bodyImage = NSImage(data: chrome.bodyImage)
        screenMask = chrome.screenMask.flatMap(NSImage.init(data:))
        screenCornerRadius = chrome.screenCornerRadius
        buttons = chrome.buttons.compactMap { button in
            NSImage(data: button.image).map {
                Button(frame: button.frame, image: $0, imageDown: button.imageDown.flatMap(NSImage.init(data:)),
                       press: button.press, onTop: button.onTop)
            }
        }
    }

    /// A black case with rounded corners, for devices without a bezel.
    init(plain screenSize: CGSize) {
        let inset: CGFloat = 14
        let radius = min(screenSize.width, screenSize.height) * 0.12
        let body = CGRect(x: 0, y: 0, width: screenSize.width + inset * 2, height: screenSize.height + inset * 2)
        (size, self.body, screen) = (body.size, body, body.insetBy(dx: inset, dy: inset))
        bodyImage = NSImage(size: body.size, flipped: true) { rect in
            NSColor(white: 0.08, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius + inset, yRadius: radius + inset).fill()
            return true
        }
        (screenMask, screenCornerRadius, buttons) = (nil, radius, [])
    }

    /// A simulator's drawings: around its screen, and a foldable's around its inner one.
    final class Set {
        private let main: SimulatorDrawing?
        private let inner: SimulatorDrawing?
        /// For the size it was drawn for: Android's changes as it turns.
        private var plain: SimulatorDrawing?

        init(_ chrome: SimulatorChrome?, inner: SimulatorChrome?) {
            (main, self.inner) = (chrome.map(SimulatorDrawing.init), inner.map(SimulatorDrawing.init))
        }

        func drawing(inner showsInner: Bool, screen: CGSize) -> SimulatorDrawing {
            if let drawing = showsInner ? inner : main { return drawing }
            if let plain, plain.screen.size == screen { return plain }
            let drawing = SimulatorDrawing(plain: screen)
            plain = drawing
            return drawing
        }
    }
}
