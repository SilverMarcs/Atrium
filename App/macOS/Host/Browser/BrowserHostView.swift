import AppKit

/// Holds a chat's web view wherever it shows: the inspector, over the chat,
/// or the hidden window it waits in. When a showing view goes away, the page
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

    // A hidden inspector keeps its views in the window, hidden.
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

    /// Shown again, such as the inspector reopened, without SwiftUI updating
    /// it: takes the page back from its hidden window.
    private func reclaim() {
        guard let browser, self !== browser.parking.contentView, window != nil, !isHiddenOrHasHiddenAncestor,
              browser.webView.window === browser.parking else { return }
        show(browser)
    }
}
