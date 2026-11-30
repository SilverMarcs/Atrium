import Foundation
import Observation

/// One chat's browser tabs: the one the chat shows, and the one its agent
/// drives, which the user can leave to try something in another.
@MainActor
@Observable
final class BrowserTabs {
    private(set) var tabs: [AgentBrowser] = []
    /// The tab the chat shows.
    var selected: AgentBrowser?
    /// The tab the agent's browser tools act on: the one it has been using,
    /// or once that's closed, the one shown when it next uses the browser.
    private(set) var agentTab: AgentBrowser?
    /// The last tab closed.
    @ObservationIgnored var onEmpty: (() -> Void)?

    /// Opens an empty tab after the one shown, and shows it.
    @discardableResult
    func newTab() -> AgentBrowser {
        let tab = AgentBrowser()
        let index = selected.flatMap(index(of:)).map { $0 + 1 } ?? tabs.endIndex
        tabs.insert(tab, at: index)
        selected = tab
        return tab
    }

    /// The tab the agent acts on, taking the one shown when it has none.
    func agentTabOpening() -> AgentBrowser {
        let tab = agentTab ?? selected ?? newTab()
        agentTab = tab
        return tab
    }

    func close(_ tab: AgentBrowser) {
        guard let index = index(of: tab) else { return }
        tabs.remove(at: index)
        tab.close()
        if agentTab === tab { agentTab = nil }
        if selected === tab { selected = tabs.indices.contains(index) ? tabs[index] : tabs.last }
        if tabs.isEmpty { onEmpty?() }
    }

    /// Moves a tab to another place in the row, such as where the user drags it.
    func move(_ tab: AgentBrowser, to index: Int) {
        guard let from = self.index(of: tab), tabs.indices.contains(index), from != index else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: index)
    }

    func closeAll() {
        for tab in tabs { close(tab) }
    }

    private func index(of tab: AgentBrowser) -> Int? {
        tabs.firstIndex { $0 === tab }
    }
}

/// The browser tabs each chat on this Mac has opened, by task ID, until the
/// chat is settled or deleted. Each tab holds a web page process, so none
/// starts before its agent or the user opens a page, and a tab nobody has
/// used or looked at for a while closes.
@MainActor
@Observable
final class AgentBrowsers {
    /// How long a tab the agent isn't using and no view shows stays open.
    static let idleLimit: Duration = .seconds(10 * 60)
    /// How long the agent's mark stays once its turn ends, in case it goes on.
    static let turnEndGrace: Duration = .seconds(4)

    private var chats: [String: BrowserTabs] = [:]
    /// A chat's first tab opened, by task ID, for the window to show it.
    @ObservationIgnored var onOpen: ((String) -> Void)?
    /// Closes tabs left idle, while any are open.
    @ObservationIgnored private var idleSweep: Task<Void, Never>?

    /// The chat's tabs, if it has opened any.
    func tabs(for taskID: String) -> BrowserTabs? {
        chats[taskID]
    }

    /// The chat's tabs, made when it has none, which tells the window to show them.
    private func tabsOpening(for taskID: String) -> BrowserTabs {
        if let tabs = chats[taskID] { return tabs }
        let tabs = BrowserTabs()
        tabs.onEmpty = { [weak self] in self?.close(taskID) }
        chats[taskID] = tabs
        startIdleSweep()
        onOpen?(taskID)
        return tabs
    }

    /// The tab the chat's agent acts on, if it has any tab to act on.
    func agentBrowser(for taskID: String) -> AgentBrowser? {
        chats[taskID].map { used($0.agentTabOpening()) }
    }

    /// The tab the chat's agent acts on, opening one when the chat has none.
    func agentBrowserOpening(for taskID: String) -> AgentBrowser {
        used(tabsOpening(for: taskID).agentTabOpening())
    }

    /// A new tab in the chat, shown, such as for a link the user opens from it.
    func newTab(for taskID: String) -> AgentBrowser {
        used(tabsOpening(for: taskID).newTab())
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

    /// A chat's agent started or stopped working, which ends its tab's mark.
    func observe(_ thread: AgentThread) {
        chats[thread.id]?.agentTab?.agentWorkingChanged(thread.status.isWorking, grace: Self.turnEndGrace)
    }

    func close(_ taskID: String) {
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
                } else if now - tab.lastUsed >= Self.idleLimit {
                    tabs.close(tab)
                }
            }
        }
    }
}
