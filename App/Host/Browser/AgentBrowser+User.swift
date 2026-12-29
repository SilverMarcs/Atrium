import AppKit
import WebKit

/// What the user does to the page's picture in the app, done to the page
/// itself as the same system events.
extension AgentBrowser {
    func take(_ input: BrowserInput) {
        // The app asks before it sends any, but the agent can start meanwhile.
        if asksBeforeUserInput {
            switch input {
            // Looking around, copying, and letting go of what was held when the agent began.
            case .gesture, .focus(false), .edit(.copy): break
            case .drag(let drag) where drag.phase == .exited: break
            case .mouse(let mouse) where [.mouseMoved, .mouseExited, .leftMouseUp, .rightMouseUp, .otherMouseUp].contains(NSEvent.EventType(rawValue: mouse.type)): break
            case .key(let key) where [.keyUp, .flagsChanged].contains(NSEvent.EventType(rawValue: key.type)): break
            default: return
            }
        }
        lastUsed = .now
        switch input {
        case .mouse(let mouse): take(mouse)
        case .gesture(let data, let location): gesture(data, at: location)
        case .key(let key): take(key)
        case .drag(let drag): take(drag)
        case .insertText(let text, let replaced):
            for _ in 0..<replaced { NSApp.sendAction(#selector(NSResponder.deleteBackward(_:)), to: webView, from: nil) }
            textInput?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        case .setMarkedText(let text, let selected):
            textInput?.setMarkedText(text, selectedRange: NSRange(selected), replacementRange: NSRange(location: NSNotFound, length: 0))
        case .unmarkText: textInput?.unmarkText()
        case .edit(let edit): NSApp.sendAction(edit.selector, to: webView, from: nil)
        case .focus(let isFocused): webView.window?.makeFirstResponder(isFocused ? webView : nil)
        }
    }

    private var textInput: (any NSTextInputClient)? { webView as? any NSTextInputClient }

    /// A point of the app's view, in the page's window.
    private func windowPoint(_ point: CGPoint) -> CGPoint? {
        webView.superview?.convert(point, to: nil)
    }

    private func take(_ mouse: BrowserInput.Mouse) {
        if mouse.type == NSEvent.EventType.mouseExited.rawValue { return pointerLeft(at: mouse.location) }
        guard let type = NSEvent.EventType(rawValue: mouse.type), let window = webView.window, let location = windowPoint(mouse.location),
              let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: NSEvent.ModifierFlags(rawValue: mouse.modifiers),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: mouse.clicks, pressure: mouse.pressure) else { return }
        switch type {
        case .leftMouseDown:
            window.makeFirstResponder(webView)
            webView.mouseDown(with: event)
        case .leftMouseUp: webView.mouseUp(with: event)
        case .leftMouseDragged: webView.mouseDragged(with: event)
        case .rightMouseDown: webView.rightMouseDown(with: event)
        case .rightMouseUp: webView.rightMouseUp(with: event)
        case .rightMouseDragged: webView.rightMouseDragged(with: event)
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            // AppKit makes these with no button number; WebKit reads it off the system event.
            guard let system = event.cgEvent else { return }
            system.setIntegerValueField(.mouseEventButtonNumber, value: Int64(mouse.button))
            guard let event = Self.event(system, at: location) else { return }
            switch type {
            case .otherMouseDown: webView.otherMouseDown(with: event)
            case .otherMouseUp: webView.otherMouseUp(with: event)
            default: webView.otherMouseDragged(with: event)
            }
        case .mouseMoved:
            track(event, with: #selector(NSResponder.mouseMoved(with:)))
            notePointer(at: mouse.location)
        default: break
        }
    }

    private func pointerLeft(at point: CGPoint) {
        guard let window = webView.window, let location = windowPoint(point), let event = NSEvent.enterExitEvent(
            with: .mouseExited, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
        track(event, with: #selector(NSResponder.mouseExited(with:)))
    }

    /// WebKit follows the pointer on its tracking area, not on WKWebView itself.
    @discardableResult
    func track(_ event: NSEvent, with action: Selector) -> Bool {
        guard let owner = webView.trackingAreas.first(where: { $0.options.contains(.mouseMoved) })?.owner as? NSObject,
              owner.responds(to: action) else { return false }
        owner.perform(action, with: event)
        return true
    }

    private func gesture(_ data: Data, at point: CGPoint) {
        guard let location = windowPoint(point), let system = CGEvent(withDataAllocator: nil, data: data as CFData),
              let event = Self.event(system, at: location) else { return }
        switch event.type {
        case .scrollWheel:
            webView.scrollWheel(with: event)
            noteSwipe(event, at: point)
        case .magnify: webView.magnify(with: event)
        case .smartMagnify: webView.smartMagnify(with: event)
        default: break
        }
    }

    /// Two fingers swiped sideways go back or forward, as in Safari, unless
    /// what's under them scrolls that way itself. WebKit's own gesture follows
    /// the fingers on the event queue, which these events aren't on.
    private func noteSwipe(_ event: NSEvent, at point: CGPoint) {
        if event.phase == .began {
            swipe = nil
            guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, canGoBack || canGoForward, webView.magnification <= 1, !asksBeforeUserInput
            else { return }
            let point = pagePoint(point)
            swipe = Swipe(scrolls: Task {
                let found = try? await webView.callAsyncJavaScript(
                    BrowserScripts.scrollsSideways, arguments: ["x": point.x, "y": point.y], in: nil, contentWorld: Self.world)
                return found as? [String] ?? ["left", "right"]
            })
        }
        guard event.momentumPhase.isEmpty, swipe != nil else { return }
        swipe?.distance.width += event.scrollingDeltaX
        swipe?.distance.height += event.scrollingDeltaY
        if event.phase == .cancelled { swipe = nil }
        guard event.phase == .ended, let swipe else { return }
        self.swipe = nil
        let distance = swipe.distance
        guard abs(distance.width) > Self.swipeDistance, abs(distance.width) > 3 * abs(distance.height) else { return }
        Task {
            let isBack = distance.width > 0
            guard await !swipe.scrolls.value.contains(isBack ? "left" : "right"), isBack ? canGoBack : canGoForward else { return }
            if isBack { try? await goBack() } else { try? await goForward() }
        }
    }

    private static var swipeDistance: CGFloat { 100 }

    private func take(_ drag: BrowserInput.Drag) {
        guard let location = windowPoint(drag.location) else { return }
        let info = BrowserDrag(at: location, in: webView.window, operations: NSDragOperation(rawValue: drag.operations))
        switch drag.phase {
        case .entered: _ = webView.draggingEntered(info)
        case .moved: _ = webView.draggingUpdated(info)
        case .exited: webView.draggingExited(info)
        case .dropped:
            if webView.prepareForDragOperation(info), webView.performDragOperation(info) { webView.concludeDragOperation(info) }
        }
    }

    /// A system event at a point of a window. `NSEvent(cgEvent:)` has no
    /// window and flips the Quartz y axis, but WebKit still reads its location
    /// in window coordinates.
    private static func event(_ event: CGEvent, at location: CGPoint) -> NSEvent? {
        event.location = CGPoint(x: location.x, y: CGDisplayBounds(CGMainDisplayID()).height - location.y)
        return NSEvent(cgEvent: event)
    }

    private func take(_ key: BrowserInput.Key) {
        guard let type = NSEvent.EventType(rawValue: key.type), let window = webView.window,
              let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: key.modifiers),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key.characters, charactersIgnoringModifiers: key.unmodified, isARepeat: key.isRepeat, keyCode: key.code)
        else { return }
        if window.firstResponder !== webView { window.makeFirstResponder(webView) }
        switch type {
        case .keyDown:
            if event.modifierFlags.contains(.command), webView.performKeyEquivalent(with: event) { return }
            webView.keyDown(with: event)
        case .keyUp: webView.keyUp(with: event)
        case .flagsChanged: webView.flagsChanged(with: event)
        default: break
        }
    }
}

/// A drag as the page's window would get it, for one that's over the app's
/// picture of the page. What's dragged is on the drag pasteboard, which
/// every process shares.
@MainActor
private final class BrowserDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation
    let draggingLocation: NSPoint
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard(name: .drag)
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { draggingPasteboard.changeCount }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(at location: NSPoint, in window: NSWindow?, operations: NSDragOperation) {
        draggingLocation = location
        draggingDestinationWindow = window
        draggingSourceOperationMask = operations
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
