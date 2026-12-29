import AppKit
import WebKit

/// WebKit ignores mouse moves in inactive windows. Give the parked page
/// an active tracking area without taking keyboard focus from the user.
private final class BrowserParkingWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    /// Goes exactly where the app shows the page, however far off screen that is.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Holds the page from its top left, as the app's view of it does.
private final class BrowserPageHost: NSView {
    override var isFlipped: Bool { true }
}

/// One of a chat's browser tabs, which its agent can drive through Diffs’
/// browser tools while the user watches, and can use, in a tab of the chat
/// area. The page runs here in the host, in a window behind the desktop, so
/// real clicks and keys reach it and it goes on with Diffs closed. The app
/// shows its picture (see `BrowserMirror`) and sends back what the user does
/// to it. A page that opens a sized popup, such as a sign-in window, gets a
/// window of its own.
@MainActor
@Observable
final class AgentBrowser: Identifiable {
    struct ConsoleEntry {
        let sequence: Int
        let level: String
        let text: String
    }

    struct NetworkEntry {
        var sequence = 0
        let id: String
        let method: String
        let url: String
        var kind: String
        var status: Int?
        var type = ""
        var duration: Int?
        var requestBody: String?
        var responseBody: String?
        var error: String?
        /// Where a download was saved.
        var savedTo: String?

        var failed: Bool { error != nil || (status ?? 0) >= 400 || status == 0 }
    }

    nonisolated let id: UUID
    let webView: WKWebView
    let isolated: Bool
    private(set) var url: URL?
    private(set) var title = ""
    private(set) var isLoading = false
    /// The site's icon, read once a page loads; nil until then, or for a site with none.
    private(set) var favicon: Data?
    @ObservationIgnored private var faviconLoad: Task<Void, Never>?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    /// The size pages lay out at; nil fills wherever the page shows.
    private(set) var viewport: BrowserViewport?
    /// Pages fill wherever they show, rather than a device's box.
    var fillsView: Bool { viewport?.fills ?? true }
    /// The agent has used the browser in its current turn, for the address
    /// bar to show. Meanwhile the user's clicks and keys ask first, and the
    /// page keeps the size it had, wherever and however big it shows.
    private(set) var isAgentUsing = false
    /// The user took the page from the agent during its turn: its browser
    /// tools refuse until the turn ends.
    @ObservationIgnored private(set) var userTookControl = false
    /// The size pages keep, in CSS pixels, while the agent uses one that fills its view.
    @ObservationIgnored private var heldSize: CGSize?
    /// When the agent last used the browser or anyone last saw it, for
    /// `AgentBrowsers` to close it once idle.
    @ObservationIgnored var lastUsed = ContinuousClock.now
    /// Clears `isAgentUsing` shortly after the agent's turn ends.
    @ObservationIgnored private var turnEnd: Task<Void, Never>?
    /// The agent's turn is under way, as it is whenever it uses the browser.
    private var agentWorking = true
    /// The user's input asks before it reaches the page: the agent is using
    /// it, and not only marked as such while its turn winds down.
    var asksBeforeUserInput: Bool { isAgentUsing && agentWorking }

    /// The agent used the browser: it stays marked for the rest of its turn.
    func noteAgentUse() {
        turnEnd?.cancel()
        agentWorking = true
        setAgentUsing(true)
    }

    /// The agent started or stopped working. Once it stops, the mark goes
    /// after `grace`, unless it starts again first, and the user's control ends.
    func agentWorkingChanged(_ isWorking: Bool, grace: Duration) {
        turnEnd?.cancel()
        agentWorking = isWorking
        guard !isWorking else { return }
        userTookControl = false
        clearFetchRule()
        guard isAgentUsing else { return }
        turnEnd = Task { [weak self] in
            guard (try? await Task.sleep(for: grace)) != nil, let self else { return }
            setAgentUsing(false)
            lastUsed = .now
        }
    }

    /// The user takes the page from the agent for the rest of its turn, if
    /// it's still under way.
    func takeControl() {
        userTookControl = agentWorking
        stopDriving()
    }

    /// Switching sessions releases the old tab and removes its test rule.
    func stopDriving() {
        turnEnd?.cancel()
        clearFetchRule()
        setAgentUsing(false)
        lastUsed = .now
    }

    private func setAgentUsing(_ using: Bool) {
        guard using != isAgentUsing else { return }
        isAgentUsing = using
        holdSize()
    }

    /// While the agent uses the page, it keeps the size it lays out at now;
    /// otherwise it follows where it shows again.
    private func holdSize() {
        heldSize = nil
        relayOut()
        if isAgentUsing, fillsView, cssSize.width > 0, cssSize.height > 0 { heldSize = cssSize }
    }

    /// Lays the page out again where it is.
    private func relayOut() {
        parking.setFrame(shownFrame ?? CGRect(origin: Self.parkedOrigin, size: parkedPageSize), display: true)
        layOut(in: CGRect(origin: .zero, size: parking.frame.size))
    }

    @ObservationIgnored private(set) var console: [ConsoleEntry] = []
    @ObservationIgnored private(set) var network: [NetworkEntry] = []
    @ObservationIgnored private var pending: [String: NetworkEntry] = [:]
    @ObservationIgnored private var sequence = 0
    /// The last entry the agent saw in a snapshot, and through browser_logs.
    @ObservationIgnored var seenInSnapshot = 0
    @ObservationIgnored var seenConsole = 0
    @ObservationIgnored var seenNetwork = 0
    private(set) var fetchSimulation: String?

    func setFetchRule(_ rule: [String: Any], summary: String?) async throws {
        // A takeover can clear the rule while WebKit is installing it. Queue
        // that cleanup behind the install and never republish it on return.
        fetchSimulation = summary
        do {
            _ = try await webView.callAsyncJavaScript("window.__diffsSetFetchRule(rule)", arguments: ["rule": rule], in: nil, contentWorld: .page)
        } catch {
            if fetchSimulation == summary { clearFetchRule() }
            throw error
        }
    }

    private func clearFetchRule() {
        guard fetchSimulation != nil else { return }
        fetchSimulation = nil
        webView.evaluateJavaScript("window.__diffsSetFetchRule?.({})", completionHandler: nil)
    }

    fileprivate func documentChanged() { fetchSimulation = nil }

    /// Requests the page is waiting on, which actions wait for.
    var inflightCount: Int { pending.count }
    /// The agent is acting, so a dialog the page opens is answered for it rather than shown.
    @ObservationIgnored var agentDialogs: (accept: Bool, text: String?)?
    /// Files the agent chose for the next file chooser the page opens; nil once it takes them.
    @ObservationIgnored var pendingUploads: [URL]?
    /// Why the latest navigation failed, until the next one starts.
    @ObservationIgnored fileprivate var loadError: (any Error)?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private let delegate = BrowserDelegate()
    fileprivate var popups: [BrowserPopup] = []
    /// The window the page is always in, so it takes real events with no app showing it.
    @ObservationIgnored let parking: NSWindow
    /// Diffs’ own script world, where the page can't reach the snapshot's element references.
    static let world = WKContentWorld.world(name: "Diffs")

    nonisolated static let loadTimeout: Duration = .seconds(20)
    private static let maximumEntries = 300
    /// The size a page lays out at off screen with no viewport set, until the agent has seen one.
    static let parkedSize = CGSize(width: 1280, height: 800)
    /// The size the agent last saw pages fill at, under the current viewport.
    /// Hiding the page keeps it, so the page doesn't change layout under the agent mid-task.
    @ObservationIgnored var seenSize: CGSize?

    init(id: UUID, isolated: Bool) {
        self.id = id
        self.isolated = isolated
        let configuration = WKWebViewConfiguration()
        // Sign-ins last across chats and relaunches, as in a browser.
        configuration.websiteDataStore = isolated ? .nonPersistent() : .default()
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        let scripts = configuration.userContentController
        scripts.addUserScript(WKUserScript(source: BrowserScripts.page, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        scripts.addUserScript(WKUserScript(source: BrowserScripts.changes, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world))
        webView = WKWebView(frame: CGRect(origin: .zero, size: Self.parkedSize), configuration: configuration)
        // Trackpad pinch zooms in and out, as in Safari.
        webView.allowsMagnification = true
        webView.isInspectable = true
        // Without this, WebKit treats a page no one can see as a background tab:
        // timers slow to about once a second and animation frames stop, so the
        // agent would test a different page than the user sees.
        let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if webView.responds(to: occlusion) { webView.perform(occlusion, with: false as NSNumber) }
        // Ordered in, since a window that was never shown keeps its page hidden
        // too. Off screen and fully transparent, because macOS can still move it
        // onto a display (seen with Stage Manager on); the page stays visible to WebKit.
        parking = BrowserParkingWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: Self.parkedSize.width, height: Self.parkedSize.height),
                                       styleMask: [.borderless], backing: .buffered, defer: false)
        parking.alphaValue = 0
        parking.isReleasedWhenClosed = false
        parking.ignoresMouseEvents = true
        parking.isExcludedFromWindowsMenu = true
        parking.collectionBehavior = [.transient, .ignoresCycle]
        parking.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        parking.isOpaque = false
        parking.backgroundColor = .clear
        parking.hasShadow = false
        parking.contentView = BrowserPageHost()
        parking.orderFrontRegardless()
        delegate.browser = self
        webView.navigationDelegate = delegate
        webView.uiDelegate = delegate
        let handler = MessageHandler { [weak self] name, body in self?.receive(name, body) }
        scripts.add(handler, contentWorld: .page, name: BrowserScripts.consoleHandler)
        scripts.add(handler, contentWorld: .page, name: BrowserScripts.networkHandler)
        observations = [
            webView.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Another site's icon is its own.
                    if view.url?.host() != self.url?.host() {
                        self.faviconLoad?.cancel()
                        self.favicon = nil
                    }
                    self.url = view.url
                }
            },
            webView.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.title = view.title ?? "" } },
            webView.observe(\.isLoading) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = view.isLoading
                    if !view.isLoading { self?.loadFavicon() }
                }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
        ]
        parking.contentView?.addSubview(webView)
        relayOut()
    }

    /// Reads the loaded page's icon: the one it links, else the site's
    /// /favicon.ico. Web pages only.
    private func loadFavicon() {
        // One read a site: another page on it keeps its icon.
        guard !isolated, favicon == nil, let page = url, page.scheme == "https" || page.scheme == "http" else { return }
        faviconLoad?.cancel()
        faviconLoad = Task { [weak self] in
            let linked = try? await self?.webView.evaluateJavaScript(
                "document.querySelector('link[rel~=\"icon\"]')?.href ?? ''", in: nil, contentWorld: Self.world) as? String
            guard let icon = linked.flatMap(URL.init(string:)) ?? URL(string: "/favicon.ico", relativeTo: page),
                  let (data, _) = try? await URLSession.shared.data(from: icon),
                  !Task.isCancelled, let image = Self.icon(data) else { return }
            self?.favicon = image
        }
    }

    /// A site's icon, small enough to go along with every change of a tab.
    private static func icon(_ data: Data) -> Data? {
        guard let image = NSImage(data: data),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: CGRect(x: 0, y: 0, width: 32, height: 32))
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The tab as the apps on this Mac show it.
    var state: BrowserTabState {
        BrowserTabState(
            id: id, isIsolated: isolated, url: url, title: title, isLoading: isLoading, favicon: favicon, canGoBack: canGoBack,
            canGoForward: canGoForward, viewport: viewport, isAgentUsing: isAgentUsing, asksBeforeUserInput: asksBeforeUserInput,
            fetchSimulation: fetchSimulation, dialog: question?.dialog, popups: popups.count)
    }

    /// Closes the page and any popups it opened.
    func close() {
        turnEnd?.cancel()
        mirror?.stop()
        answer(nil)
        for popup in popups { popup.window.close() }
        popups = []
        webView.stopLoading()
        webView.removeFromSuperview()
        parking.close()
    }

    // MARK: - Where the page shows

    /// Off every display, where the page waits while no app shows it.
    private static let parkedOrigin = CGPoint(x: -10_000, y: -10_000)

    /// The app showing the page, its picture, and where on screen it shows.
    private(set) var viewer: UUID?
    @ObservationIgnored private var mirror: BrowserMirror?
    @ObservationIgnored private var shownFrame: CGRect?
    /// Takes the page's picture to the app showing it.
    @ObservationIgnored var onFrame: ((BrowserMirror.Frame, UUID) -> Void)?
    /// The page's pointer changed as the user moved over it.
    @ObservationIgnored var onCursor: ((BrowserCursor) -> Void)?
    @ObservationIgnored private var cursorCheck: Task<Void, Never>?
    @ObservationIgnored private var cursorPoint: CGPoint?
    @ObservationIgnored private var cursor = BrowserCursor.arrow

    /// Two fingers moving over the page: how far, and which ways what's under them can scroll.
    struct Swipe {
        var distance = CGSize.zero
        let scrolls: Task<[String], Never>
    }
    @ObservationIgnored var swipe: Swipe?

    /// An app shows the page, its tab in the chat area.
    var isOnScreen: Bool { viewer != nil }

    private var parkedPageSize: CGSize { heldSize ?? seenSize ?? viewport?.size ?? Self.parkedSize }

    /// An app shows the page in `frame`, or stopped with nil. The page's
    /// window goes right there on screen, behind the desktop picture: menus the
    /// page opens then land where the user clicked.
    func show(in frame: BrowserFrame?, for viewer: UUID) {
        guard let frame, frame.rect.width >= 1, frame.rect.height >= 1 else {
            guard self.viewer == viewer else { return }
            self.viewer = nil
            shownFrame = nil
            mirror?.stop()
            mirror = nil
            lastUsed = .now
            // Nobody's left to answer.
            answer(nil)
            parking.alphaValue = 0
            return relayOut()
        }
        let isSame = self.viewer == viewer && shownFrame?.size == frame.rect.size
        self.viewer = viewer
        shownFrame = frame.rect
        // Still out of sight, but a clear window's picture would come out clear.
        parking.alphaValue = 1
        if isSame { parking.setFrameOrigin(frame.rect.origin) } else { relayOut() }
        guard frame.isVisible else {
            // Still shown, and laid out as it was, but not drawn for now.
            mirror?.stop()
            mirror = nil
            return
        }
        if mirror == nil {
            mirror = BrowserMirror(window: parking) { [weak self] picture in
                guard let self, let viewer = self.viewer else { return }
                onFrame?(picture, viewer)
            }
        }
        mirror?.show(size: frame.rect.size, scale: frame.scale)
    }

    /// A point of the app's view, in the page's CSS pixels.
    func pagePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - webView.frame.minX) / webView.pageZoom, y: (point.y - webView.frame.minY) / webView.pageZoom)
    }

    /// Notices what's under the pointer, for the app's own to match: WebKit
    /// only sets it for the frontmost window. One look at a time.
    func notePointer(at point: CGPoint) {
        cursorPoint = pagePoint(point)
        guard cursorCheck == nil else { return }
        cursorCheck = Task { [weak self] in
            while let self, let point = cursorPoint {
                cursorPoint = nil
                let name = try? await webView.callAsyncJavaScript(
                    BrowserScripts.cursor, arguments: ["x": point.x, "y": point.y], in: nil, contentWorld: Self.world) as? String
                let cursor = name.flatMap(BrowserCursor.init(rawValue:)) ?? .arrow
                if cursor != self.cursor {
                    self.cursor = cursor
                    onCursor?(cursor)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
            self?.cursorCheck = nil
        }
    }

    /// Lays the page out in a view showing it: filling it (zoomed out to a
    /// computer's least width when narrower), or at the viewport's size or
    /// the size held for the agent, zoomed out to fit when the view is smaller.
    func layOut(in bounds: CGRect) {
        let scale: Double
        let box: (size: CGSize, margin: Double)? = if let viewport, !viewport.fills {
            (viewport.size, 12)
        } else {
            heldSize.map { ($0, 0) }
        }
        if let box {
            // A margin around a device's box on screen; the hidden window is the box's own size.
            let area = isOnScreen ? bounds.insetBy(dx: box.margin, dy: box.margin) : bounds
            // Not yet sized: no zoom to work out.
            guard area.width > 0, area.height > 0 else { return }
            scale = min(1, area.width / box.size.width, area.height / box.size.height)
            // Unrounded, so the page lays out at exactly the box's CSS size.
            let size = CGSize(width: box.size.width * scale, height: box.size.height * scale)
            webView.frame = CGRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                                   width: size.width, height: size.height)
        } else {
            let least = viewport?.width ?? 0
            scale = bounds.width > 0 && least > bounds.width ? bounds.width / least : 1
            webView.frame = bounds
        }
        if abs(webView.pageZoom - scale) > 0.000_01 { webView.pageZoom = scale }
    }

    /// Lays pages out at a device's or another size, or fills the view with nil.
    /// A change of device user agent reloads the page, so the site sees it.
    func setViewport(_ viewport: BrowserViewport?) async {
        let userAgent = viewport?.device?.userAgent
        let agentChanged = userAgent != self.viewport?.device?.userAgent
        if viewport != self.viewport { seenSize = nil }
        self.viewport = viewport
        // Laid out now, so the size the agent reads back is the new one, then held at it.
        holdSize()
        if agentChanged {
            webView.customUserAgent = userAgent
            if webView.url != nil { try? await reload() }
        }
    }

    /// The size pages lay out at now, in CSS pixels.
    var cssSize: CGSize {
        let zoom = max(webView.pageZoom, 0.01)
        return CGSize(width: (webView.bounds.width / zoom).rounded(), height: (webView.bounds.height / zoom).rounded())
    }

    // MARK: - Navigating

    /// The URL an address names, taking a bare host as https and localhost as
    /// http; nil for anything but a web page or a file.
    static func url(from address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/") { return URL(filePath: text) }
        let local = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1") || text.hasPrefix("[::1]")
        let full = text.contains("://") || text.hasPrefix("about:") ? text : (local ? "http://" : "https://") + text
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(),
              ["http", "https", "file", "about"].contains(scheme) else { return nil }
        return url
    }

    /// What the user typed in an address field: the address it names, or else a web search.
    static func url(fromTyped typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isAddress = !text.contains(" ") && (text.contains(".") || text.contains(":") || text.hasPrefix("localhost") || text.hasPrefix("/"))
        if isAddress, let url = url(from: text) { return url }
        var search = URLComponents(string: "https://www.google.com/search")
        search?.queryItems = [URLQueryItem(name: "q", value: text)]
        return search?.url
    }

    /// Opens what the user typed in an address field.
    func open(typed: String) {
        guard let url = Self.url(fromTyped: typed) else { return }
        Task { try? await open(url) }
    }

    func open(_ url: URL, loadingUntil deadline: ContinuousClock.Instant = .now + loadTimeout) async throws {
        try await navigate(until: deadline) {
            if url.isFileURL {
                webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            } else {
                webView.load(URLRequest(url: url))
            }
        }
    }

    func goBack(loadingUntil deadline: ContinuousClock.Instant = .now + loadTimeout) async throws {
        guard webView.canGoBack else { throw ToolServer.Failure("There's no page to go back to.") }
        try await navigate(until: deadline) { webView.goBack() }
    }

    func goForward(loadingUntil deadline: ContinuousClock.Instant = .now + loadTimeout) async throws {
        guard webView.canGoForward else { throw ToolServer.Failure("There's no page to go forward to.") }
        try await navigate(until: deadline) { webView.goForward() }
    }

    func reload(loadingUntil deadline: ContinuousClock.Instant = .now + loadTimeout) async throws {
        try await navigate(until: deadline) { webView.reload() }
    }

    /// Starts a navigation and waits for it to load, or gives up waiting
    /// at the deadline while it still loads.
    private func navigate(until deadline: ContinuousClock.Instant, _ start: () -> WKNavigation?) async throws {
        loadError = nil
        _ = start()
        try? await Task.sleep(for: .milliseconds(150))
        while webView.isLoading, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if let loadError {
            throw ToolServer.Failure("Couldn't load the page: \(loadError.localizedDescription)")
        }
    }

    // MARK: - Console and network

    private func nextSequence() -> Int {
        sequence += 1
        return sequence
    }

    func log(_ level: String, _ text: String) {
        console.append(ConsoleEntry(sequence: nextSequence(), level: level, text: text))
        if console.count > Self.maximumEntries { console.removeFirst(console.count - Self.maximumEntries) }
    }

    func record(_ entry: NetworkEntry) {
        var entry = entry
        entry.sequence = nextSequence()
        network.append(entry)
        if network.count > Self.maximumEntries { network.removeFirst(network.count - Self.maximumEntries) }
    }

    private func receive(_ name: String, _ body: [String: Any]) {
        if name == BrowserScripts.consoleHandler {
            log(body["level"] as? String ?? "log", body["text"] as? String ?? "")
            return
        }
        guard let id = body["id"] as? String else { return }
        let phase = body["phase"] as? String
        var entry = pending.removeValue(forKey: id) ?? NetworkEntry(
            id: id, method: body["method"] as? String ?? "GET", url: body["url"] as? String ?? "", kind: body["kind"] as? String ?? "fetch")
        if let request = body["requestBody"] as? String { entry.requestBody = request }
        if phase == "start" {
            pending[id] = entry
            return
        }
        entry.status = (body["status"] as? NSNumber)?.intValue
        entry.type = body["type"] as? String ?? ""
        entry.duration = (body["duration"] as? NSNumber)?.intValue
        entry.responseBody = body["responseBody"] as? String
        entry.error = body["error"] as? String
        record(entry)
    }

    /// Forgets requests that never answered, as a new page starts loading.
    fileprivate func pageStarted() {
        pending.removeAll()
    }

    // MARK: - Dialogs and popups

    /// What the page asks the user, which the app showing it puts to them.
    private struct Question {
        let dialog: BrowserTabState.Dialog
        let answer: CheckedContinuation<Answer?, Never>
    }

    enum Answer {
        case text(String)
        case files([URL])
    }

    private var question: Question?

    /// The user's answer, or nil when they cancelled or stopped showing the page.
    func answer(_ answer: Answer?, to id: UUID? = nil) {
        guard let question, id == nil || question.dialog.id == id else { return }
        self.question = nil
        question.answer.resume(returning: answer)
    }

    private func ask(_ kind: BrowserTabState.Dialog.Kind, message: String = "") async -> Answer? {
        // A page can only have one open, but a popup of it can ask too.
        answer(nil)
        return await withCheckedContinuation { continuation in
            question = Question(dialog: .init(kind: kind, message: message), answer: continuation)
        }
    }

    /// Answers a dialog the agent set off as it asked, and notes it for the
    /// agent. Asks the user about any other in the app showing the page, or
    /// dismisses it when no one can see the page.
    fileprivate func dialog(_ kind: String, message: String, defaultText: String? = nil) async -> String? {
        if let choice = agentDialogs {
            log("dialog", "\(kind) “\(message)” was \(choice.accept ? "accepted" : "dismissed").")
            return choice.accept ? (choice.text ?? defaultText ?? "") : nil
        }
        guard isOnScreen else {
            log("dialog", "\(kind) “\(message)” was dismissed while no one could see the page.")
            return nil
        }
        let question: BrowserTabState.Dialog.Kind = switch kind {
        case "alert": .alert
        case "prompt": .prompt(defaultText: defaultText ?? "")
        default: .confirm
        }
        guard case .text(let text) = await ask(question, message: message) else { return nil }
        return text
    }

    /// The files for a file chooser: those the agent chose, or else the user's pick.
    fileprivate func chooseFiles(_ parameters: WKOpenPanelParameters) async -> [URL]? {
        if let files = pendingUploads {
            pendingUploads = nil
            return parameters.allowsMultipleSelection ? files : Array(files.prefix(1))
        }
        guard isOnScreen, case .files(let files) = await ask(
            .chooseFiles(multiple: parameters.allowsMultipleSelection, folders: parameters.allowsDirectories)) else { return nil }
        return files
    }

    /// Opens a popup the page asked for in a window of its own, keeping its
    /// link to the page so a sign-in can hand its result back.
    fileprivate func openPopup(configuration: WKWebViewConfiguration, features: WKWindowFeatures) -> WKWebView {
        let size = CGSize(width: features.width?.doubleValue ?? 500, height: features.height?.doubleValue ?? 640)
        let popup = BrowserPopup(configuration: configuration, size: size, delegate: delegate)
        popups.append(popup)
        log("popup", "The page opened a popup window for the user.")
        return popup.webView
    }

    fileprivate func closePopup(_ webView: WKWebView) {
        popups.removeAll { popup in
            guard popup.webView === webView else { return false }
            popup.window.close()
            return true
        }
    }

    /// The addresses of popups open for the user.
    var openPopups: [String] {
        popups.removeAll { !$0.window.isVisible }
        return popups.map { $0.webView.url?.absoluteString ?? "about:blank" }
    }

    // MARK: - Downloads

    /// Where a download goes: the user's Downloads for their own, a scratch
    /// folder for the agent's, so testing doesn't fill Downloads.
    fileprivate func destination(for filename: String) -> URL {
        let folder = agentDialogs == nil
            ? URL.downloadsDirectory
            : FileManager.default.temporaryDirectory.appending(path: "Diffs Browser Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let base = (filename as NSString).deletingPathExtension, ext = (filename as NSString).pathExtension
        var url = folder.appending(path: filename)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return url
    }
}

/// A popup window a page opened, such as a sign-in.
private final class BrowserPopup {
    let window: NSWindow
    let webView: WKWebView
    private var observation: NSKeyValueObservation?

    init(configuration: WKWebViewConfiguration, size: CGSize, delegate: BrowserDelegate) {
        webView = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        webView.allowsMagnification = true
        webView.uiDelegate = delegate
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        observation = webView.observe(\.title) { [weak window] view, _ in
            MainActor.assumeIsolated { window?.title = view.title ?? "" }
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        // The host is never in front by itself; the app showing the page lets it.
        NSApp.activate()
    }
}

/// Follows the tab's loads and answers what its pages ask of the window.
private final class BrowserDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    weak var browser: AgentBrowser?
    private var downloads: [ObjectIdentifier: (url: String, file: URL?)] = [:]

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        record(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        record(error, in: webView)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        browser?.documentChanged()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        browser?.pageStarted()
    }

    private func record(_ error: any Error, in webView: WKWebView) {
        // A navigation replaced by another isn't a failure, nor is a page that became a download.
        let code = (error as NSError).code
        guard webView === browser?.webView, code != NSURLErrorCancelled, code != 102 else { return }
        browser?.loadError = error
        browser?.log("error", "Couldn't load the page: \(error.localizedDescription)")
    }

    /// Notes the page's own status, and saves what it can't show as a download.
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, let url = http.url {
            browser?.record(AgentBrowser.NetworkEntry(
                id: "doc-\(UUID().uuidString)", method: "GET", url: url.absoluteString, kind: "document", status: http.statusCode,
                type: http.value(forHTTPHeaderField: "Content-Type") ?? ""))
        }
        return response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
        downloads[ObjectIdentifier(download)] = (navigationResponse.response.url?.absoluteString ?? "", nil)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
        downloads[ObjectIdentifier(download)] = (navigationAction.request.url?.absoluteString ?? "", nil)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let browser else { return nil }
        let file = browser.destination(for: suggestedFilename)
        downloads[ObjectIdentifier(download)]?.file = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        var record = AgentBrowser.NetworkEntry(id: "dl-\(UUID().uuidString)", method: "GET", url: entry.url, kind: "download", status: 200)
        record.savedTo = entry.file?.path(percentEncoded: false)
        browser?.record(record)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard let entry = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        browser?.record(AgentBrowser.NetworkEntry(id: "dl-\(UUID().uuidString)", method: "GET", url: entry.url, kind: "download", status: 0,
                                                  error: error.localizedDescription))
    }

    /// A sized popup, as a sign-in opens, gets its own window; links and
    /// plain new windows open in the same tab, so the agent stays on the page it's driving.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser else { return nil }
        if windowFeatures.width == nil, windowFeatures.height == nil {
            if action.request.url != nil { webView.load(action.request) }
            return nil
        }
        return browser.openPopup(configuration: configuration, features: windowFeatures)
    }

    func webViewDidClose(_ webView: WKWebView) {
        browser?.closePopup(webView)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await browser?.dialog("alert", message: message)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await browser?.dialog("confirm", message: message) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        await browser?.dialog("prompt", message: prompt, defaultText: defaultText)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        await browser?.chooseFiles(parameters)
    }
}

private final class MessageHandler: NSObject, WKScriptMessageHandler {
    let receive: (String, [String: Any]) -> Void

    init(receive: @escaping (String, [String: Any]) -> Void) {
        self.receive = receive
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        receive(message.name, body)
    }
}
