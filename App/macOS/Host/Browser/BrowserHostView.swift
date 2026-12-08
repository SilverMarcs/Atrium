import AppKit

/// Holds a chat's web view wherever it shows: its tab in the chat area, or
/// the hidden window it waits in. When a showing view goes away, the page
/// goes back to its hidden window, so the agent can keep using it.
final class BrowserHostView: NSView {
    private weak var browser: AgentBrowser?

    override var isFlipped: Bool { true }

    func show(_ browser: AgentBrowser) {
        self.browser = browser
        if self !== browser.parking.contentView { browser.hosts.add(self) }
        if browser.webView.superview !== self {
            subviews.forEach { $0.removeFromSuperview() }
            addSubview(browser.webView)
        }
        needsLayout = true
        browser.layOut(in: bounds)
    }

    /// SwiftUI sizes the view after it's shown, so the page follows each new size.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        guard let browser, browser.webView.superview === self else { return }
        browser.layOut(in: bounds)
    }

    override func layout() {
        super.layout()
        guard let browser, browser.webView.superview === self else { return }
        browser.layOut(in: bounds)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { leave() } else { reclaim() }
    }

    // A view hidden in place keeps its place in the window.
    override func viewDidHide() {
        super.viewDidHide()
        leave()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reclaim()
    }

    private func leave() {
        guard let browser, self !== browser.parking.contentView else { return }
        browser.hostLeft(self)
    }

    /// Shown again without SwiftUI updating it: takes the page back from its
    /// hidden window.
    private func reclaim() {
        guard let browser, self !== browser.parking.contentView, window != nil, !isHiddenOrHasHiddenAncestor,
              browser.webView.window === browser.parking else { return }
        show(browser)
    }

    // MARK: - Asking before the user takes the page

    /// For a click on the page, or a key typed into it, while the agent uses
    /// it: asks whether the user takes control, and reports that the event
    /// mustn't go on. Shortcuts and scrolling go through.
    func asksToTakeControl(before event: NSEvent) -> Bool {
        guard let browser, browser.webView.superview === self, self !== browser.parking.contentView,
              let window, event.window === window, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return false }
        if event.type == .keyDown {
            guard !event.modifierFlags.contains(.command), let focused = window.firstResponder as? NSView,
                  focused.isDescendant(of: browser.webView) else { return false }
        } else {
            // Whatever's on top of the page, such as the chat's card, takes its own clicks.
            guard let content = window.contentView,
                  let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                  hit.isDescendant(of: browser.webView) else { return false }
        }
        askToTakeControl()
        return true
    }

    private func askToTakeControl() {
        guard let browser, let window else { return }
        let alert = NSAlert()
        alert.messageText = "The agent is using this page"
        alert.informativeText = "Take control to use it yourself. The agent is told and leaves the browser alone for the rest of its turn."
        alert.addButton(withTitle: "Take Control")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak browser] response in
            guard response == .alertFirstButtonReturn else { return }
            browser?.takeControl()
        }
    }
}
