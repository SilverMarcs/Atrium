import Foundation
import Observation

/// A tab in a chat's area beside the chat itself: a file or diff, a page
/// of the chat's browser, another chat (its side chat or a subagent), or
/// one of the chat's simulators.
enum StageTab: Identifiable, Equatable {
    case editor(EditorTab)
    case browser(AgentBrowser)
    case chat(ChatTab)
    case simulator(SimulatorTab)

    var id: ObjectIdentifier {
        switch self {
        case .editor(let tab): ObjectIdentifier(tab)
        case .browser(let browser): ObjectIdentifier(browser)
        case .chat(let tab): ObjectIdentifier(tab)
        case .simulator(let tab): ObjectIdentifier(tab)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Another chat in a tab of the chat it belongs to, as the same chat view.
@MainActor
final class ChatTab {
    /// Which chat the tab shows.
    enum Source: Equatable {
        /// Whichever side chat the chat, by task ID, has now, so starting a
        /// new one shows in the same tab.
        case sideChat(of: String)
        /// One of the chat's subagents, by task ID.
        case subagent(String)
    }

    let host: HostClient
    let source: Source

    init(host: HostClient, source: Source) {
        self.host = host
        self.source = source
    }

    /// The chat, once its host lists it.
    var item: HostTask? {
        let task = switch source {
        case .sideChat(let parentID): host.tasks?.sideChat(of: parentID)
        case .subagent(let id): host.task(id)
        }
        return task.map { HostTask(host: host, task: $0) }
    }

    /// A subagent answers only to its own agent, so it has no composer.
    var hasComposer: Bool {
        if case .sideChat = source { true } else { false }
    }
}

/// What a chat's area holds besides the chat: its tabs, in the order the
/// strip shows them, and the one shown in the chat's place. Not saved.
@MainActor
@Observable
final class ChatStage {
    private(set) var tabs: [StageTab] = []
    /// The tab shown in the chat's place; nil shows the chat.
    private(set) var selected: StageTab?
    /// The chat shows in a card over the tab shown.
    var showsCard = false
    /// The size the card was dragged to; nil sizes it from the chat area.
    var cardSize: CGSize?
    /// The card shows the whole chat rather than only its composer; it
    /// opens again as it was left.
    var cardShowsChat = false
    /// Puts the cursor in the address field of the browser tab just opened.
    private(set) var addressFocus: (tab: ObjectIdentifier, count: Int)?

    /// What was shown before, latest first; nil for the chat.
    @ObservationIgnored private var recent: [StageTab?] = []
    @ObservationIgnored private weak var browsers: BrowserTabs?

    func select(_ tab: StageTab?) {
        guard tab != selected else { return }
        recent.removeAll { $0 == selected }
        recent.insert(selected, at: 0)
        show(tab)
    }

    /// Shows a file or diff: the tab that already has it, else the preview
    /// tab for a look, else a new tab after the one shown.
    func open(_ request: ProjectEditor.Request, in project: Project) {
        let editors = tabs.compactMap { if case .editor(let tab) = $0 { tab } else { nil } }
        let tab: EditorTab
        if let existing = editors.first(where: { $0.content == request.content }) {
            tab = existing
            if !request.preview { tab.pin() }
        } else if request.preview, let preview = editors.first(where: \.isPreview) {
            tab = preview
            tab.show(request.content)
        } else {
            tab = EditorTab(request.content, project: project, isPreview: request.preview)
            tab.onClose = { [weak self, weak tab] in
                if let self, let tab { remove(.editor(tab)) }
            }
            insert(.editor(tab))
        }
        tab.pendingScrollLine = request.scrollLine
        tab.highlightRequest = request.highlight
        select(.editor(tab))
    }

    /// Closes a tab: a file with unsaved changes is shown to ask about them first.
    func close(_ tab: StageTab) {
        switch tab {
        case .editor(let editor):
            if editor.isDirty { select(tab) }
            editor.close()
        case .browser(let browser):
            remove(tab)
            browsers?.close(browser)
        case .chat:
            // The chat itself stays, for the next time it's opened.
            remove(tab)
        case .simulator(let simulator):
            remove(tab)
            simulator.close()
        }
    }

    /// The tab showing a simulator.
    func simulatorTab(_ udid: String) -> SimulatorTab? {
        tabs.lazy.compactMap { if case .simulator(let tab) = $0, tab.udid == udid { tab } else { nil } }.first
    }

    /// Shows a simulator's tab, the one that already shows it if there is one.
    func openSimulator(_ tab: SimulatorTab) {
        let tab = tab.udid.flatMap(simulatorTab) ?? tab
        if !tabs.contains(.simulator(tab)) { insert(.simulator(tab)) }
        select(.simulator(tab))
    }

    /// Shows another chat: the tab that already has it, or a new one after the tab shown.
    func openChat(_ source: ChatTab.Source, on host: HostClient) {
        let existing = tabs.first { if case .chat(let tab) = $0 { tab.source == source } else { false } }
        let tab = existing ?? .chat(ChatTab(host: host, source: source))
        if existing == nil { insert(tab) }
        select(tab)
    }

    /// Moves a tab to another place in the strip, such as where it's dragged.
    func move(_ tab: StageTab, to index: Int) {
        guard let from = tabs.firstIndex(of: tab), tabs.indices.contains(index), from != index else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: index)
    }

    /// The next or previous of the chat and the strip's tabs, round and round.
    func cycle(by offset: Int) {
        let all: [StageTab?] = [nil] + tabs
        let index = all.firstIndex(of: selected) ?? 0
        select(all[(index + offset + all.count) % all.count])
    }

    /// The chat, or back from it to the tab shown last.
    func toggleChat() {
        if selected != nil {
            select(nil)
        } else if let tab = recent.lazy.compactMap({ $0 }).first ?? tabs.last {
            select(tab)
        }
    }

    /// Takes in the chat's browser tabs as they open and close: a new one
    /// goes after the tab shown, without taking its place, as the agent's
    /// pages do while it works.
    func sync(_ browsers: BrowserTabs?) {
        self.browsers = browsers
        let open = browsers?.tabs ?? []
        for case .browser(let browser) in tabs where !open.contains(where: { $0 === browser }) {
            remove(.browser(browser))
        }
        var anchor = selected
        for browser in open where !tabs.contains(.browser(browser)) {
            insert(.browser(browser), after: anchor)
            anchor = .browser(browser)
        }
    }

    /// Takes in the chat's simulators as they join and leave it: a new one
    /// goes after the tab shown, without taking its place, as the agent's
    /// pages do. A tab still choosing its simulator stays.
    func sync(simulators udids: [String], make: (String) -> SimulatorTab) {
        for case .simulator(let tab) in tabs {
            if let udid = tab.udid, !udids.contains(udid) { remove(.simulator(tab)) }
        }
        var anchor = selected
        for udid in udids where simulatorTab(udid) == nil {
            let tab = StageTab.simulator(make(udid))
            insert(tab, after: anchor)
            anchor = tab
        }
    }

    func focusAddress(of browser: AgentBrowser) {
        addressFocus = (ObjectIdentifier(browser), (addressFocus?.count ?? 0) + 1)
    }

    // MARK: - Private

    private func insert(_ tab: StageTab, after anchor: StageTab? = nil) {
        let anchor = anchor ?? selected
        let index = anchor.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? tabs.endIndex
        tabs.insert(tab, at: index)
    }

    /// Takes a tab out, showing what was shown before it: another tab or the chat.
    private func remove(_ tab: StageTab) {
        tabs.removeAll { $0 == tab }
        recent.removeAll { $0 == tab }
        guard selected == tab else { return }
        show(recent.isEmpty ? nil : recent.removeFirst())
    }

    private func show(_ tab: StageTab?) {
        selected = tab
        if tab == nil { showsCard = false }
        if case .browser(let browser) = tab { browsers?.lastShown = browser }
        if case .simulator(let simulator) = tab { simulator.makeCurrent() }
    }
}
