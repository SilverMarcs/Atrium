import AppKit
import IOSurface

/// Shows a page's live picture, which the host sends, and sends back what the
/// user does to it. The page itself is a web view in the host, laid out at
/// this view's size and place on screen, so the two match point for point.
final class BrowserMirrorView: NSView {
    private weak var browser: BrowserTab?
    private let picture = CALayer()
    /// Lets the host draw into the picture shown, once another takes its place.
    private var taken: (@Sendable () -> Void)?
    private var reported: BrowserFrame?
    private var observers: [any NSObjectProtocol] = []
    private var dialog: UUID?
    /// The key being typed, while input methods look at it.
    private var typing: NSEvent?
    private var marked = NSMutableAttributedString()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        // Keeps its size while the page catches up with a resize.
        picture.contentsGravity = .topLeft
        picture.anchorPoint = .zero
        picture.isGeometryFlipped = true
        layer?.masksToBounds = true
        layer?.addSublayer(picture)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        // What a web page takes.
        registerForDraggedTypes([.fileURL, .URL, .string, .html, .rtf, .png, .tiff])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    // MARK: - Showing

    func show(_ browser: BrowserTab) {
        if self.browser !== browser {
            leave()
            self.browser = browser
            clear()
        }
        setAccessibilityLabel(browser.title.isEmpty ? "Web page" : browser.title)
        report()
        present(browser.dialog)
    }

    func show(_ surface: IOSurface, taken: @escaping @Sendable () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contentsScale = window?.backingScaleFactor ?? 2
        picture.contents = surface
        CATransaction.commit()
        self.taken?()
        self.taken = taken
    }

    private func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = nil
        CATransaction.commit()
        taken?()
        taken = nil
    }

    // MARK: - Where it shows

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
        report()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let window else { return leave() }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeBackingPropertiesNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
        }
        report()
    }

    // A view hidden in place keeps its place in the window.
    override func viewDidHide() {
        super.viewDidHide()
        leave()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        report()
    }

    isolated deinit {
        leave()
        clear()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Tells the host where the page shows, whenever that changes.
    private func report() {
        guard let browser else { return }
        guard canShow, let window else { return leave() }
        let frame = BrowserFrame(rect: window.convertToScreen(convert(bounds, to: nil)), scale: window.backingScaleFactor,
                                 isVisible: window.occlusionState.contains(.visible))
        guard frame != reported || browser.view !== self else { return }
        // The page only sends a new picture once it changes, so this one carries on from the last.
        if let last = browser.view, last !== self { takePicture(from: last) }
        reported = frame
        browser.view = self
        browser.views.add(self)
        browser.showed(in: frame)
    }

    /// Whether the page can show here at all.
    private var canShow: Bool {
        guard let window else { return false }
        return !window.isMiniaturized && !isHiddenOrHasHiddenAncestor && bounds.width >= 1 && bounds.height >= 1
    }

    private func takePicture(from other: BrowserMirrorView) {
        guard let surface = other.picture.contents else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contentsScale = other.picture.contentsScale
        picture.contents = surface
        CATransaction.commit()
        taken?()
        (taken, other.taken) = (other.taken, nil)
    }

    func reportAgain() {
        reported = nil
        report()
    }

    private func leave() {
        guard reported != nil else { return }
        reported = nil
        dialog = nil
        guard let browser else { return }
        browser.views.remove(self)
        guard browser.view === self else { return }
        // Another view of it that's still there has it back.
        if let other = browser.views.allObjects.first(where: { $0.browser === browser && $0.canShow }) { return other.reportAgain() }
        browser.view = nil
        browser.showed(in: nil)
    }

    // MARK: - The page's questions

    /// Puts what the page asks to the user, in a sheet.
    private func present(_ dialog: BrowserTabState.Dialog?) {
        guard dialog?.id != self.dialog else { return }
        self.dialog = dialog?.id
        guard let dialog, let window, let browser else { return }
        if case .chooseFiles(let multiple, let folders) = dialog.kind {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = multiple
            panel.canChooseDirectories = folders
            return panel.beginSheetModal(for: window) { [weak browser] response in
                browser?.choose(response == .OK ? panel.urls : nil, for: dialog.id)
            }
        }
        let alert = NSAlert()
        alert.messageText = dialog.message
        let field = NSTextField(string: "")
        field.frame.size.width = 260
        if case .prompt(let text) = dialog.kind {
            field.stringValue = text
            alert.accessoryView = field
        }
        alert.addButton(withTitle: "OK")
        if dialog.kind != .alert { alert.addButton(withTitle: "Cancel") }
        alert.beginSheetModal(for: window) { [weak browser] response in
            browser?.answer(dialog.id, with: response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    // MARK: - Mouse

    /// Asks before the user's input reaches a page its agent is using, and
    /// says whether it may go on.
    private func mayAct() -> Bool {
        guard let browser else { return false }
        guard browser.asksBeforeUserInput else { return true }
        window?.askToTakeControl(of: "page") { [weak browser] in browser?.takeControl() }
        return false
    }

    private func send(_ event: NSEvent) {
        let isPress = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        browser?.send(.mouse(.init(
            type: event.type.rawValue, location: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags.rawValue,
            clicks: event.type == .mouseMoved ? 0 : event.clickCount, button: event.type == .mouseMoved ? 0 : event.buttonNumber,
            pressure: isPress ? 1 : event.type == .mouseMoved ? 0 : event.pressure)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard mayAct() else { return }
        unmarkText()
        send(event)
    }

    override func mouseUp(with event: NSEvent) { send(event) }
    override func mouseDragged(with event: NSEvent) { send(event) }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if mayAct() { send(event) }
    }
    override func rightMouseUp(with event: NSEvent) { send(event) }
    override func rightMouseDragged(with event: NSEvent) { send(event) }
    override func otherMouseDown(with event: NSEvent) { if mayAct() { send(event) } }
    override func otherMouseUp(with event: NSEvent) { send(event) }
    override func otherMouseDragged(with event: NSEvent) { send(event) }
    override func mouseMoved(with event: NSEvent) { send(event) }
    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        // Such as for a menu that shows while the pointer is over it.
        browser?.send(.mouse(.init(type: event.type.rawValue, location: convert(event.locationInWindow, from: nil),
                                   modifiers: event.modifierFlags.rawValue, clicks: 0, button: 0, pressure: 0)))
    }

    override func scrollWheel(with event: NSEvent) { sendGesture(event) }
    override func magnify(with event: NSEvent) { sendGesture(event) }
    override func smartMagnify(with event: NSEvent) { sendGesture(event) }

    private func sendGesture(_ event: NSEvent) {
        guard let data = event.cgEvent?.data as Data? else { return }
        browser?.send(.gesture(data, location: convert(event.locationInWindow, from: nil)))
    }

    // MARK: - Drops

    private func send(_ phase: BrowserInput.Drag.Phase, _ sender: any NSDraggingInfo) {
        browser?.send(.drag(.init(phase: phase, location: convert(sender.draggingLocation, from: nil),
                                  operations: sender.draggingSourceOperationMask.rawValue)))
    }

    /// What a drop would do, as far as can be told without waiting for the page.
    private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
        guard let browser, !browser.asksBeforeUserInput else { return [] }
        return [.copy, .move, .link, .generic].first(where: sender.draggingSourceOperationMask.contains) ?? []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = operation(for: sender)
        if !operation.isEmpty { send(.entered, sender) }
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = operation(for: sender)
        if !operation.isEmpty { send(.moved, sender) }
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if let sender { send(.exited, sender) }
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard !operation(for: sender).isEmpty else { return false }
        send(.dropped, sender)
        return true
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    func cursorChanged() {
        guard let window, window.isKeyWindow,
              bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return }
        cursor.set()
    }

    private var cursor: NSCursor {
        switch browser?.cursor ?? .arrow {
        case .arrow: .arrow
        case .pointingHand: .pointingHand
        case .text: .iBeam
        case .crosshair: .crosshair
        case .openHand: .openHand
        case .closedHand: .closedHand
        case .resizeLeftRight: .columnResize
        case .resizeUpDown: .rowResize
        case .notAllowed: .operationNotAllowed
        case .contextualMenu: .contextualMenu
        }
    }

    // MARK: - Keys

    override func becomeFirstResponder() -> Bool {
        browser?.send(.focus(true))
        return true
    }

    override func resignFirstResponder() -> Bool {
        unmarkText()
        browser?.send(.focus(false))
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard mayAct() else { return }
        typing = event
        // Input methods get to see each key first: what they don't change goes on as the key itself.
        interpretKeyEvents([event])
        typing = nil
    }

    override func keyUp(with event: NSEvent) { sendKey(event) }
    override func flagsChanged(with event: NSEvent) { sendKey(event) }

    /// Shortcuts: the menu bar's own first, then the page's.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.type == .keyDown, event.modifierFlags.contains(.command) else { return false }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        guard mayAct() else { return true }
        sendKey(event)
        return true
    }

    private func sendKey(_ event: NSEvent) {
        let hasCharacters = event.type != .flagsChanged
        browser?.send(.key(.init(
            type: event.type.rawValue, characters: hasCharacters ? event.characters ?? "" : "",
            unmodified: hasCharacters ? event.charactersIgnoringModifiers ?? "" : "", code: event.keyCode,
            modifiers: event.modifierFlags.rawValue, isRepeat: hasCharacters && event.isARepeat)))
    }

    // MARK: - Editing

    private func edit(_ edit: BrowserInput.Edit) {
        // Copying takes nothing from the agent.
        if edit == .copy || mayAct() { browser?.send(.edit(edit)) }
    }

    @objc func copy(_ sender: Any?) { edit(.copy) }
    @objc func cut(_ sender: Any?) { edit(.cut) }
    @objc func paste(_ sender: Any?) { edit(.paste) }
    @objc func pasteAsPlainText(_ sender: Any?) { edit(.pasteAsPlainText) }
    @objc func undo(_ sender: Any?) { edit(.undo) }
    @objc func redo(_ sender: Any?) { edit(.redo) }
    @objc func delete(_ sender: Any?) { edit(.delete) }
    override func selectAll(_ sender: Any?) { edit(.selectAll) }
}

/// What input methods, dictation and the character viewer type.
extension BrowserMirrorView: @MainActor NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        let wasMarked = marked.length > 0
        marked = NSMutableAttributedString()
        if let typing, !wasMarked, text == typing.characters, replacementRange.length == 0 || replacementRange.location == NSNotFound {
            sendKey(typing)
        } else if typing != nil || mayAct() {
            let replaced = wasMarked || replacementRange.location == NSNotFound ? 0 : replacementRange.length
            browser?.send(.insertText(text, replacing: replaced))
        }
    }

    override func doCommand(by selector: Selector) {
        if let typing { sendKey(typing) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        marked = NSMutableAttributedString(string: text)
        browser?.send(.setMarkedText(text, selected: Range(selectedRange) ?? 0..<0))
    }

    func unmarkText() {
        guard marked.length > 0 else { return }
        marked = NSMutableAttributedString()
        inputContext?.discardMarkedText()
        browser?.send(.unmarkText)
    }

    func hasMarkedText() -> Bool { marked.length > 0 }
    func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: marked.length, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where candidates show: by the pointer, since only the page knows where its cursor is.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        NSRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 1))
    }
}
