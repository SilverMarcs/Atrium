import Foundation
import Observation

/// One chat's browser tabs, in the order they opened, and the one its agent
/// drives, which the user can leave to try something in another. Where they
/// sit in the chat area's strip, and which one shows, is the chat's stage's.
@MainActor
@Observable
final class BrowserTabs {
    private(set) var tabs: [AgentBrowser] = []
    /// The tab the chat area showed last, which the agent takes up when it
    /// has none of its own.
    var lastShown: AgentBrowser?
    /// The tab the agent's browser tools act on: the one it has been using,
    /// or once that's closed, the one shown last when it next uses the browser.
    private(set) var agentTab: AgentBrowser?
    /// The normal tab to return to after a signed-out test.
    @ObservationIgnored private weak var sharedTab: AgentBrowser?
    /// The last tab closed.
    @ObservationIgnored var onEmpty: (() -> Void)?

    /// Opens an empty tab.
    @discardableResult
    func newTab(id: UUID = UUID(), isolated: Bool = false) -> AgentBrowser {
        add(AgentBrowser(id: id, isolated: isolated))
    }

    private func add(_ tab: AgentBrowser) -> AgentBrowser {
        tab.onPopup = { [weak self, unowned tab] in
            let popup = AgentBrowser(popupOf: tab, configuration: $0, size: $1)
            popup.onClose = { [weak self, weak popup] in if let popup { self?.close(popup) } }
            return self?.addPopup(popup, of: tab) ?? popup
        }
        tabs.append(tab)
        return tab
    }

    /// The agent goes on in a popup of its page, and back there once it closes.
    private func addPopup(_ popup: AgentBrowser, of opener: AgentBrowser) -> AgentBrowser {
        if agentTab === opener {
            popup.continueUse(of: opener)
            agentTab = popup
        }
        return add(popup)
    }

    /// The tab the agent acts on, taking the one shown last when it has none.
    func agentTabOpening(isolated: Bool? = nil) -> AgentBrowser {
        // Only browser_open chooses a session. Subsequent tools follow that tab.
        let tab: AgentBrowser
        switch isolated {
        case true:
            tab = newTab(isolated: true)
        case false:
            tab = sharedTab ?? lastShown.flatMap { $0.isolated ? nil : $0 } ?? newTab()
        case nil:
            tab = agentTab ?? lastShown ?? newTab()
        }
        // A popup closes once it's done, so its page is what to come back to.
        if !tab.isolated, tab.opener == nil { sharedTab = tab }
        if tab !== agentTab {
            agentTab?.stopDriving()
            agentTab = tab
        }
        return tab
    }

    func close(_ tab: AgentBrowser) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        tabs.removeAll { $0 === tab }
        tab.close()
        if agentTab === tab {
            agentTab = tab.opener.flatMap { opener in tabs.first { $0 === opener } }
            agentTab?.log("popup", "The popup closed, so you're back on the page that opened it.")
        }
        if sharedTab === tab { sharedTab = nil }
        if lastShown === tab { lastShown = nil }
        if tabs.isEmpty { onEmpty?() }
    }

    func closeAll() {
        for tab in tabs { close(tab) }
    }
}

/// The browser tabs each chat on this Mac has opened, by task ID, until the
/// chat is settled or deleted. Each tab holds a web page process, so none
/// starts before its agent or the user opens a page, and a tab nobody has
/// used or looked at for a while closes.
@MainActor
@Observable
final class AgentBrowsers {
    /// Every chat's tabs, as the apps on this Mac show them.
    var state: [String: BrowserTabsState] {
        chats.mapValues { BrowserTabsState(tabs: $0.tabs.map(\.state)) }
    }

    var hasTabs: Bool { !chats.isEmpty }

    var isRecording: Bool { recordings.values.contains(where: \.isRecording) }

    func stopRecordings() async {
        for recording in recordings.values { await recording.stop() }
    }

    func tab(_ id: UUID) -> (tab: AgentBrowser, in: BrowserTabs)? {
        for tabs in chats.values {
            if let tab = tabs.tabs.first(where: { $0.id == id }) { return (tab, tabs) }
        }
        return nil
    }

    /// An app that showed pages is gone.
    func viewerLeft(_ viewer: UUID) {
        for tab in chats.values.flatMap(\.tabs) where tab.viewer == viewer { tab.show(in: nil, for: viewer) }
    }

    /// How long a tab the agent isn't using and no view shows stays open.
    static let idleLimit: Duration = .seconds(10 * 60)
    /// How long the agent's mark stays once its turn ends, in case it goes on.
    static let turnEndGrace: Duration = .seconds(4)

    private var chats: [String: BrowserTabs] = [:]
    /// Each chat's latest recording by its agent, kept once stopped so
    /// stopping again returns its movie, until the chat closes.
    @ObservationIgnored var recordings: [String: ScreenRecording] = [:]
    /// Closes tabs left idle, while any are open.
    @ObservationIgnored private var idleSweep: Task<Void, Never>?

    /// The chat's tabs, if it has opened any.
    func tabs(for taskID: String) -> BrowserTabs? {
        chats[taskID]
    }

    /// The chat's tabs, made when it has none.
    private func tabsOpening(for taskID: String) -> BrowserTabs {
        if let tabs = chats[taskID] { return tabs }
        let tabs = BrowserTabs()
        tabs.onEmpty = { [weak self] in self?.close(taskID) }
        chats[taskID] = tabs
        startIdleSweep()
        return tabs
    }

    /// The tab the chat's agent acts on, if it has any tab to act on.
    func agentBrowser(for taskID: String) -> AgentBrowser? {
        chats[taskID].map { used($0.agentTabOpening()) }
    }

    /// The tab the chat's agent acts on, opening one when the chat has none.
    func agentBrowserOpening(for taskID: String, isolated: Bool) -> AgentBrowser {
        used(tabsOpening(for: taskID).agentTabOpening(isolated: isolated))
    }

    /// A new tab in the chat, such as for a link the user opens from it.
    func newTab(for taskID: String, id: UUID) -> AgentBrowser {
        used(tabsOpening(for: taskID).newTab(id: id))
    }

    private func used(_ tab: AgentBrowser) -> AgentBrowser {
        tab.lastUsed = .now
        return tab
    }

    /// The chat's agent used its browser: its tab is marked as in use for the
    /// rest of the agent's turn, however many pages the turn goes through.
    func noteAgentUse(by taskID: String) {
        chats[taskID]?.agentTab?.noteAgentUse()
    }

    /// A chat's agent started or stopped working, which ends its marks: on
    /// its tab, and on the page that opened it while that's a popup.
    func observe(_ thread: AgentThread) {
        for tab in chats[thread.id]?.tabs ?? [] { tab.agentWorkingChanged(thread.status.isWorking, grace: Self.turnEndGrace) }
    }

    func close(_ taskID: String) {
        if let recording = recordings.removeValue(forKey: taskID) { Task { await recording.stop() } }
        chats.removeValue(forKey: taskID)?.closeAll()
        if chats.isEmpty {
            idleSweep?.cancel()
            idleSweep = nil
        }
    }

    /// Once a minute, closes each tab that's been neither used by its agent
    /// nor shown anywhere for `idleLimit`. A tab on screen counts as in use,
    /// since the user may be using it.
    private func startIdleSweep() {
        guard idleSweep == nil else { return }
        idleSweep = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.closeIdle()
            }
        }
    }

    private func closeIdle() {
        let now = ContinuousClock.now
        for tabs in chats.values {
            for tab in tabs.tabs {
                if tab.isAgentUsing || tab.isOnScreen {
                    tab.lastUsed = now
                    // A popup hands its result back to its page.
                    tab.opener?.lastUsed = now
                } else if now - tab.lastUsed >= Self.idleLimit {
                    tabs.close(tab)
                }
            }
        }
    }
}
