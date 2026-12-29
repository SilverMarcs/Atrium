import AppKit
import IOSurface
import Observation

/// The browser tabs each chat on this Mac has open, by task ID. The pages
/// run in the host; these are its tabs as the app shows them.
@MainActor
@Observable
final class HostBrowsers {
    private var chats: [String: BrowserTabs] = [:]
    @ObservationIgnored weak var host: MacHost?

    /// The chat's tabs, if it has any open.
    func tabs(for taskID: String) -> BrowserTabs? { chats[taskID] }

    func tab(_ id: UUID) -> BrowserTab? {
        chats.values.lazy.flatMap(\.tabs).first { $0.id == id }
    }

    /// Opens a tab in a chat, on a page or empty.
    func newTab(for taskID: String, opening url: URL? = nil) -> BrowserTab {
        let tab = BrowserTab(BrowserTabState(id: UUID(), url: url, isLoading: url != nil), in: self)
        let tabs = chats[taskID] ?? BrowserTabs(in: self)
        tabs.tabs.append(tab)
        chats[taskID] = tabs
        tab.isOpening = true
        // At once, so the host knows the tab by the time it hears it shows.
        host?.send(.browser(.newTab(id: tab.id, taskID: taskID, url: url))) { [weak self] reply in
            // The host never opened it.
            if case .failure = reply { self?.remove(tab) }
            tab.isOpening = false
        }
        return tab
    }

    fileprivate func remove(_ tab: BrowserTab) {
        for (taskID, tabs) in chats {
            tabs.tabs.removeAll { $0 === tab }
            if tabs.tabs.isEmpty { chats[taskID] = nil }
        }
    }

    func send(_ request: BrowserRequest) { host?.send(.browser(request)) }

    /// Takes in the host's tabs, keeping those the host hasn't heard of yet.
    func apply(_ state: [String: BrowserTabsState]) {
        for (taskID, new) in state {
            let tabs = chats[taskID] ?? BrowserTabs(in: self)
            let known = tabs.tabs
            var next = new.tabs.map { state in
                guard let tab = known.first(where: { $0.id == state.id }) else { return BrowserTab(state, in: self) }
                tab.apply(state)
                return tab
            }
            next += known.filter { tab in tab.isOpening && !next.contains { $0 === tab } }
            if !next.elementsEqual(known, by: ===) { tabs.tabs = next }
            if chats[taskID] == nil, !next.isEmpty { chats[taskID] = tabs }
        }
        for (taskID, tabs) in chats where state[taskID] == nil {
            let opening = tabs.tabs.filter(\.isOpening)
            if opening.isEmpty { chats[taskID] = nil } else if opening.count != tabs.tabs.count { tabs.tabs = opening }
        }
    }

    func show(_ surface: IOSurface, ofTab id: UUID, taken: @escaping @Sendable () -> Void) {
        guard let view = tab(id)?.view else { return taken() }
        view.show(surface, taken: taken)
    }

    /// A host that just started, or lost the app for a moment, doesn't know what's on screen.
    func hostConnected() {
        for tab in chats.values.flatMap(\.tabs) { tab.view?.reportAgain() }
    }
}

/// One chat's browser tabs, in the order they opened. Where they sit in the
/// chat area's strip, and which one shows, is the chat's stage's.
@MainActor
@Observable
final class BrowserTabs {
    fileprivate(set) var tabs: [BrowserTab] = []
    @ObservationIgnored private let browsers: HostBrowsers

    fileprivate init(in browsers: HostBrowsers) {
        self.browsers = browsers
    }

    /// The chat area shows a tab, which its agent takes up when it has none of its own.
    func shown(_ tab: BrowserTab) {
        browsers.send(.shown(tab: tab.id))
    }

    func close(_ tab: BrowserTab) {
        browsers.remove(tab)
        browsers.send(.close(tab: tab.id))
    }
}

/// A browser tab of a chat: its page as the host last described it, and what
/// the user can do to it.
@MainActor
@Observable
@dynamicMemberLookup
final class BrowserTab: Identifiable {
    nonisolated let id: UUID
    private var state: BrowserTabState
    private(set) var favicon: NSImage?
    /// Asked for, and not among the host's tabs yet.
    @ObservationIgnored fileprivate(set) var isOpening = false
    /// The view that shows the page now.
    @ObservationIgnored weak var view: BrowserMirrorView?
    /// Every view of the page there is: while one takes another's place, there are two.
    @ObservationIgnored let views = NSHashTable<BrowserMirrorView>.weakObjects()
    /// The pointer over the page.
    @ObservationIgnored var cursor = BrowserCursor.arrow {
        didSet { if cursor != oldValue { view?.cursorChanged() } }
    }
    @ObservationIgnored private let browsers: HostBrowsers

    fileprivate init(_ state: BrowserTabState, in browsers: HostBrowsers) {
        id = state.id
        self.state = state
        self.browsers = browsers
        favicon = state.favicon.flatMap(NSImage.init(data:))
    }

    subscript<Value>(dynamicMember key: KeyPath<BrowserTabState, Value>) -> Value { state[keyPath: key] }

    fileprivate func apply(_ new: BrowserTabState) {
        guard new != state else { return }
        let old = state
        state = new
        if new.favicon != old.favicon { favicon = new.favicon.flatMap(NSImage.init(data:)) }
        // The page opened a window of its own, which the host can only bring
        // to the front with this app's leave.
        if new.popups > old.popups, NSApp.isActive, let host = HostLauncher.runningHost {
            NSApp.yieldActivation(to: host)
            host.activate(from: .current)
        }
    }

    func open(typed: String) { browsers.send(.open(tab: id, typed: typed)) }
    func goBack() { browsers.send(.goBack(tab: id)) }
    func goForward() { browsers.send(.goForward(tab: id)) }
    func reload() { browsers.send(.reload(tab: id)) }
    func stopLoading() { browsers.send(.stopLoading(tab: id)) }
    func setViewport(_ viewport: BrowserViewport?) { browsers.send(.setViewport(tab: id, viewport)) }
    func send(_ input: BrowserInput) { browsers.send(.input(tab: id, input)) }
    func answer(_ dialog: UUID, with text: String?) { browsers.send(.answer(tab: id, dialog: dialog, text: text)) }
    func choose(_ files: [URL]?, for dialog: UUID) { browsers.send(.choose(tab: id, dialog: dialog, files: files)) }
    /// Where the page shows, or nil once it doesn't.
    func showed(in frame: BrowserFrame?) { browsers.send(.view(tab: id, frame)) }

    /// The user takes the page from the chat's agent for the rest of its turn.
    func takeControl() {
        // At once, so what the user does next doesn't ask again.
        state.isAgentUsing = false
        state.asksBeforeUserInput = false
        browsers.send(.takeControl(tab: id))
    }

    /// Does what the user asked of the page, such as going back or
    /// somewhere else: straight away, or while the agent uses the page,
    /// once the user takes control.
    func userActs(_ action: @escaping () -> Void) {
        guard state.asksBeforeUserInput else { return action() }
        (NSApp.keyWindow ?? NSApp.mainWindow)?.askToTakeControl(of: "page") { [weak self] in
            self?.takeControl()
            action()
        }
    }
}
