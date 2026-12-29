import AppKit
import IOSurface
import QuartzCore

/// A simulator's screen inside its bezel, live, which takes the Mac's mouse,
/// trackpad and keyboard as touches and keys:
/// - click and drag to touch, and drag up from the bottom edge to go home;
/// - hold Option to touch with two fingers mirrored around the middle, to pinch;
/// - scroll and pinch on the trackpad to drag and pinch the screen;
/// - click the side buttons to press them;
/// - once clicked, keys go to the simulator: ⌘V pastes the Mac's clipboard,
///   ⇧⌘H goes home and ⌘← ⌘→ turn the device.
///
/// While the chat's agent uses the simulator, the user's touches and keys
/// ask whether they take control first, and go nowhere.
///
/// The host sends the screen's pictures while the view shows, and takes the
/// input to the simulator.
final class SimulatorDisplayView: NSView {
    weak var simulators: HostSimulators?

    /// The simulator it shows.
    var udid: String? {
        willSet { if udid != newValue { stopWatching() } }
        didSet { if udid != oldValue { updateWatching() } }
    }

    /// The tab it shows in, which says whether the agent is using it.
    weak var tab: SimulatorTab?

    var showsBezel = true {
        didSet {
            guard showsBezel != oldValue else { return }
            rebuild()
        }
    }

    /// The device around the screen that shows; each of a foldable's has its own.
    var drawing: SimulatorDrawing? {
        didSet { if drawing !== oldValue { rebuild() } }
    }

    var isBooted = false {
        didSet {
            guard isBooted != oldValue else { return }
            updateWatching()
        }
    }

    /// How far the device is turned clockwise, in quarter turns.
    var quarterTurns = 0 {
        didSet {
            guard quarterTurns != oldValue else { return }
            needsLayout = true
        }
    }

    /// The device as drawn, turned as it is, with the margin around it: its
    /// size at actual size, which the view that zooms it sizes it to.
    var deviceSize: CGSize {
        let turned = quarterTurns % 2 == 0 ? drawn.size : CGSize(width: drawn.height, height: drawn.width)
        return CGSize(width: turned.width + Self.margin * 2, height: turned.height + Self.margin * 2)
    }

    /// The room left around the device.
    static let margin: CGFloat = 12

    private let deviceLayer = CALayer()
    private let screenLayer = CALayer()
    private var buttonLayers: [(button: SimulatorDrawing.Button, layer: CALayer)] = []
    /// What's drawn of the device, and where its screen sits.
    private var drawn = CGRect.zero
    private var screenRect = CGRect.zero
    /// The ID its pictures come under, while it's on screen.
    private var watch: UUID?
    /// Tells the host the picture shown isn't any more, once another takes its place.
    private var taken: (@Sendable () -> Void)?

    private enum Gesture {
        case touch(pinch: Bool)
        case button(Int)
    }
    private var gesture: Gesture?
    /// A scroll or pinch drag in progress, as fractions of the upright screen.
    private var scrollFinger: CGPoint?
    private var scrollEnd: Task<Void, Never>?
    /// A scroll that started off the screen, which moves the view, not a finger.
    private var isPanning = false
    private var pinch: (center: CGPoint, spread: CGFloat)?
    /// Mac key codes.
    private var heldKeys: Set<UInt16> = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { udid != nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        screenLayer.backgroundColor = NSColor.black.cgColor
        screenLayer.contentsGravity = .resize
        screenLayer.masksToBounds = true
        deviceLayer.actions = ["transform": NSNull(), "position": NSNull(), "bounds": NSNull()]
        screenLayer.actions = ["contents": NSNull()]
        layer?.addSublayer(deviceLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layers

    private func rebuild() {
        deviceLayer.sublayers = nil
        buttonLayers = []
        guard let drawing else { return }
        let contentsScale = window?.backingScaleFactor ?? 2
        if showsBezel {
            drawn = CGRect(origin: .zero, size: drawing.size)
            screenRect = drawing.screen
            for button in drawing.buttons where !button.onTop {
                addButton(button, scale: contentsScale)
            }
            if let image = drawing.bodyImage {
                let body = CALayer()
                body.frame = drawing.body
                body.contents = image.layerContents(forContentsScale: contentsScale * 2)
                body.contentsGravity = .resize
                deviceLayer.addSublayer(body)
            }
        } else {
            drawn = CGRect(origin: .zero, size: drawing.screen.size)
            screenRect = drawn
        }
        screenLayer.frame = screenRect
        screenLayer.mask = nil
        screenLayer.cornerRadius = 0
        if let mask = drawing.screenMask {
            let maskLayer = CALayer()
            maskLayer.frame = CGRect(origin: .zero, size: screenRect.size)
            maskLayer.contents = mask.layerContents(forContentsScale: contentsScale * 2)
            maskLayer.contentsGravity = .resize
            screenLayer.mask = maskLayer
        } else {
            screenLayer.cornerRadius = drawing.screenCornerRadius
        }
        deviceLayer.addSublayer(screenLayer)
        if showsBezel {
            for button in drawing.buttons where button.onTop {
                addButton(button, scale: contentsScale)
            }
        }
        deviceLayer.bounds = drawn
        needsLayout = true
    }

    private func addButton(_ button: SimulatorDrawing.Button, scale: CGFloat) {
        let layer = CALayer()
        layer.frame = button.frame
        layer.contents = button.image.layerContents(forContentsScale: scale * 2)
        layer.contentsGravity = .resize
        layer.actions = ["contents": NSNull()]
        deviceLayer.addSublayer(layer)
        buttonLayers.append((button, layer))
    }

    override func layout() {
        super.layout()
        guard drawn.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        deviceLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        // The view is flipped, so a positive angle turns the device clockwise.
        deviceLayer.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateWatching()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateWatching()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateWatching()
    }

    // MARK: - Pictures

    /// Gets pictures only while it's on screen and the simulator runs.
    private func updateWatching() {
        guard isBooted, window != nil, !isHiddenOrHasHiddenAncestor, let udid else { return stopWatching() }
        if watch == nil { watch = simulators?.watch(udid, in: self) }
    }

    private func stopWatching() {
        releaseInput()
        if let watch { simulators?.stopWatching(watch) }
        watch = nil
        screenLayer.contents = nil
        taken?()
        taken = nil
    }

    func show(_ picture: IOSurface, taken: @escaping @Sendable () -> Void) {
        // The simulator redraws the same picture in place, but it comes as a
        // new object each time, which has Core Animation read it again.
        screenLayer.contents = picture
        self.taken?()
        self.taken = taken
    }

    // MARK: - Geometry

    /// A point in this view, in the device's own upright drawing.
    private func devicePoint(_ event: NSEvent) -> CGPoint {
        devicePoint(fromView: convert(event.locationInWindow, from: nil))
    }

    private func devicePoint(fromView point: CGPoint) -> CGPoint {
        let angle = CGFloat(quarterTurns) * .pi / 2
        let x = point.x - bounds.midX
        let y = point.y - bounds.midY
        // Undo the clockwise turn.
        let upright = CGPoint(x: x * cos(angle) + y * sin(angle), y: -x * sin(angle) + y * cos(angle))
        return CGPoint(x: upright.x + drawn.width / 2, y: upright.y + drawn.height / 2)
    }

    /// A point of the drawing as a fraction of the upright screen.
    private func screenFraction(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - screenRect.minX) / screenRect.width, y: (point.y - screenRect.minY) / screenRect.height)
    }

    /// A move in this view as a move in fractions of the upright screen.
    private func screenFractionDelta(dx: CGFloat, dy: CGFloat) -> CGPoint {
        let angle = CGFloat(quarterTurns) * .pi / 2
        let x = dx, y = dy
        let upright = CGPoint(x: x * cos(angle) + y * sin(angle), y: -x * sin(angle) + y * cos(angle))
        return CGPoint(x: upright.x / screenRect.width, y: upright.y / screenRect.height)
    }

    // MARK: - Input

    /// To the simulator it shows, which the tab may have changed already.
    private func send(_ event: SimulatorInputEvent) {
        guard let udid, let tab else { return }
        simulators?.send(.input(.init(taskID: tab.taskID, udid: udid), event))
    }

    private func perform(_ action: SimulatorAction) {
        guard let udid else { return }
        simulators?.send(.act(udid: udid, action))
    }

    // MARK: - Asking before the user takes the simulator

    /// For a touch or key while the agent uses the simulator: asks whether
    /// the user takes control, and reports that the input mustn't go on.
    private func asksFirst() -> Bool {
        guard let tab, tab.asksBeforeUserInput, let window else { return false }
        // Keys held now would come up in the sheet, so stay down in the simulator.
        releaseInput()
        window.askToTakeControl(of: "simulator") { [weak tab] in tab?.takeControl() }
        return true
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard isBooted else { return }
        let point = devicePoint(event)
        if showsBezel, let index = buttonLayers.firstIndex(where: { $0.button.frame.contains(point) }) {
            guard !asksFirst() else { return }
            let entry = buttonLayers[index]
            if let down = entry.button.imageDown {
                entry.layer.contents = down.layerContents(forContentsScale: (window?.backingScaleFactor ?? 2) * 2)
            }
            send(.button(entry.button.press, down: true))
            gesture = .button(index)
            return
        }
        guard screenRect.contains(point), !asksFirst() else { return }
        let fraction = screenFraction(point)
        let pinch = event.modifierFlags.contains(.option)
        send(.touch(.began, at: fraction, second: pinch ? mirrored(fraction) : nil))
        gesture = .touch(pinch: pinch)
    }

    override func mouseDragged(with event: NSEvent) {
        guard case .touch(let pinch) = gesture else { return }
        let fraction = screenFraction(devicePoint(event))
        send(.touch(.moved, at: fraction, second: pinch ? mirrored(fraction) : nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { gesture = nil }
        switch gesture {
        case .touch(let pinch):
            let fraction = screenFraction(devicePoint(event))
            send(.touch(.ended, at: fraction, second: pinch ? mirrored(fraction) : nil))
        case .button(let index):
            let entry = buttonLayers[index]
            entry.layer.contents = entry.button.image.layerContents(forContentsScale: (window?.backingScaleFactor ?? 2) * 2)
            send(.button(entry.button.press, down: false))
        case nil:
            break
        }
    }

    private func mirrored(_ fraction: CGPoint) -> CGPoint {
        CGPoint(x: 1 - fraction.x, y: 1 - fraction.y)
    }

    /// Scrolling drags a finger across the screen from under the pointer,
    /// lifting it once the scroll ends, so iOS flings as it would after a swipe.
    /// Scrolling that starts off the screen, such as on the bezel, scrolls
    /// the zoomed view instead.
    override func scrollWheel(with event: NSEvent) {
        guard isBooted, gesture == nil else { return super.scrollWheel(with: event) }
        // A mouse wheel has no phases: each turn starts afresh.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) { isPanning = false }
        if isPanning { return super.scrollWheel(with: event) }
        let start = devicePoint(event)
        if event.phase == .began || (scrollFinger == nil && event.momentumPhase.isEmpty) {
            guard screenRect.contains(start) else {
                isPanning = true
                return super.scrollWheel(with: event)
            }
            endScroll()
            guard !asksFirst() else { return }
            let fraction = screenFraction(start)
            scrollFinger = fraction
            send(.touch(.began, at: fraction, second: nil))
        }
        guard var finger = scrollFinger else { return }
        // Momentum after the fingers leave is iOS's to add.
        guard event.momentumPhase.isEmpty else { return }
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { dx *= 12; dy *= 12 }
        // The finger follows the content: with natural scrolling the deltas already do.
        if !event.isDirectionInvertedFromDevice { dx = -dx; dy = -dy }
        let delta = screenFractionDelta(dx: dx, dy: dy)
        finger = CGPoint(x: min(max(finger.x + delta.x, 0.02), 0.98), y: min(max(finger.y + delta.y, 0.02), 0.98))
        scrollFinger = finger
        send(.touch(.moved, at: finger, second: nil))
        if event.phase == .ended || event.phase == .cancelled {
            endScroll()
        } else {
            // A mouse wheel has no phases; its drag ends when the wheel stops.
            scrollEnd?.cancel()
            scrollEnd = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(event.phase.isEmpty ? 150 : 400))) != nil else { return }
                self?.endScroll()
            }
        }
    }

    private func endScroll() {
        scrollEnd?.cancel()
        scrollEnd = nil
        guard let finger = scrollFinger else { return }
        scrollFinger = nil
        send(.touch(.ended, at: finger, second: nil))
    }

    /// Pinching on the trackpad spreads two fingers around the pointer.
    /// Pinching off the screen zooms the view instead.
    override func magnify(with event: NSEvent) {
        guard isBooted, gesture == nil else { return super.magnify(with: event) }
        if event.phase != .began, pinch == nil { return super.magnify(with: event) }
        switch event.phase {
        case .began:
            let point = devicePoint(event)
            guard screenRect.contains(point) else { return super.magnify(with: event) }
            guard !asksFirst() else { return }
            pinch = (screenFraction(point), 0.08)
            if let pinch { send(.touch(.began, at: finger(pinch, -1), second: finger(pinch, 1))) }
        case .changed:
            guard var current = pinch else { return }
            current.spread = min(max(current.spread * (1 + event.magnification), 0.01), 0.45)
            pinch = current
            send(.touch(.moved, at: finger(current, -1), second: finger(current, 1)))
        default:
            guard let current = pinch else { return }
            pinch = nil
            send(.touch(.ended, at: finger(current, -1), second: finger(current, 1)))
        }
    }

    private func finger(_ pinch: (center: CGPoint, spread: CGFloat), _ side: CGFloat) -> CGPoint {
        CGPoint(x: pinch.center.x + side * pinch.spread, y: pinch.center.y)
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard isBooted else { return super.keyDown(with: event) }
        // iOS repeats a held key itself.
        guard !event.isARepeat, !asksFirst() else { return }
        heldKeys.insert(event.keyCode)
        send(.key(event.keyCode, down: true))
    }

    override func keyUp(with event: NSEvent) {
        // Only keys it pressed: one asked about never went down.
        guard heldKeys.remove(event.keyCode) != nil else { return }
        send(.key(event.keyCode, down: false))
    }

    override func flagsChanged(with event: NSEvent) {
        guard isBooted else { return }
        let key = event.keyCode
        let flag: NSEvent.ModifierFlags
        switch key {
        case 0x37, 0x36: flag = .command
        case 0x38, 0x3C: flag = .shift
        case 0x3A, 0x3D: flag = .option
        case 0x3B, 0x3E: flag = .control
        // Caps Lock reports its state, not the key.
        case 0x39: return tap(key)
        default: return
        }
        let down = event.modifierFlags.contains(flag) && !heldKeys.contains(key)
        if down { heldKeys.insert(key) } else { heldKeys.remove(key) }
        send(.key(key, down: down))
    }

    private func tap(_ key: UInt16) {
        send(.key(key, down: true))
        send(.key(key, down: false))
    }

    /// ⌘ shortcuts the simulator handles, rather than Diffs’ menus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, isBooted,
              event.type == .keyDown, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let shift = event.modifierFlags.contains(.shift)
        switch (key, event.keyCode) {
        case ("h", _) where shift:
            guard !asksFirst() else { return true }
            send(.press(.home))
            return true
        case (_, 0x7B):
            guard !asksFirst() else { return true }
            perform(.rotate(clockwise: false))
            return true
        case (_, 0x7C):
            guard !asksFirst() else { return true }
            perform(.rotate(clockwise: true))
            return true
        case ("v", _):
            guard !asksFirst() else { return true }
            if let text = NSPasteboard.general.string(forType: .string) { perform(.paste(text)) }
            return true
        case ("a", _), ("c", _), ("x", _), ("z", _), ("f", _), ("b", _), ("i", _), ("u", _), (_, 0x24), (_, 0x33), (_, 0x7D), (_, 0x7E):
            guard !asksFirst() else { return true }
            tap(event.keyCode)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func resignFirstResponder() -> Bool {
        releaseInput()
        return super.resignFirstResponder()
    }

    /// Lets go of every key, finger and button, so none stays down in the simulator.
    private func releaseInput() {
        for key in heldKeys { send(.key(key, down: false)) }
        heldKeys = []
        endScroll()
        if let current = pinch {
            pinch = nil
            send(.touch(.ended, at: finger(current, -1), second: finger(current, 1)))
        }
        if case .button(let index) = gesture, index < buttonLayers.count {
            let button = buttonLayers[index].button
            send(.button(button.press, down: false))
        }
        gesture = nil
    }
}
