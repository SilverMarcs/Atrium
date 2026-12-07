import AppKit
import Observation

/// A tab of what a chat shows beside itself, in its inspector or, expanded,
/// in the chat's place: the project's files, changes or commands, the
/// chat's pull requests, a file, a page of the chat's browser, another chat
/// (its side chat or a subagent), or one of the chat's simulators.
enum StageTab: Identifiable, Equatable {
    case files(FilesTab)
    case changes(ChangesTab)
    case commands(CommandsTab)
    case pullRequests(PullRequestsTab)
    case editor(EditorTab)
    case browser(AgentBrowser)
    case chat(ChatTab)
    case simulator(SimulatorTab)

    var id: ObjectIdentifier {
        switch self {
        case .files(let tab): ObjectIdentifier(tab)
        case .changes(let tab): ObjectIdentifier(tab)
        case .commands(let tab): ObjectIdentifier(tab)
        case .pullRequests(let tab): ObjectIdentifier(tab)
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

/// The project's file tree, with the file picked in it beside it. Too
/// narrow for both, the tree and the file take turns.
@MainActor
@Observable
final class FilesTab {
    /// The file picked, in an editor of the tab's own; nil until one is.
    private(set) var editor: EditorTab?
    /// Whether the tree and the file show side by side or take turns.
    var listDetail = ListDetailState()

    /// The editor while its file is on screen.
    var shownEditor: EditorTab? { listDetail.isDetailOnScreen ? editor : nil }

    /// Shows a file beside the tree, once any unsaved changes to the one
    /// shown are saved or dropped.
    func show(_ url: URL, in project: Project) {
        if let editor, editor.project === project {
            editor.show(url)
        } else {
            editor = EditorTab(url, project: project)
        }
    }
}

/// The project's changes, every repository's in one list.
@MainActor
final class ChangesTab {}

/// The project's commands and the chat's background shells.
@MainActor
final class CommandsTab {}

/// The chat's pull requests as a list, with the page of the one picked in
/// it beside it. Too narrow for both, the list and the page take turns; a
/// chat with just one shows its page alone.
@MainActor
@Observable
final class PullRequestsTab {
    /// The chat's host, which any chat shown with it is on too.
    let host: HostClient
    /// Whose pull requests it lists: the chat's, or those of the chat shown
    /// with it, such as its side chat, when one was last opened from there.
    private(set) var taskID: String
    /// The pull request picked, by its link; nil until one is.
    private(set) var selection: URL?
    /// Whether the list and the page show side by side or take turns.
    var listDetail = ListDetailState()

    /// Each pull request's page, made the first time it shows and kept, so
    /// what it read is still there on the way back to it.
    @ObservationIgnored private var models: [URL: PullRequestPageModel] = [:]

    init(host: HostClient, taskID: String) {
        self.host = host
        self.taskID = taskID
    }

    /// The pull requests as the chat has them now.
    var pullRequests: [PullRequest] { host.task(taskID)?.pullRequests ?? [] }

    /// Whether the list shows: not for a chat with only one pull request.
    var showsList: Bool { pullRequests.count > 1 }

    /// The pull request whose page is on screen: the only one; else, while
    /// the page shows in the list's place, the one picked; side by side,
    /// the one picked, or the first while it isn't there.
    var shown: PullRequest? {
        let all = pullRequests
        if all.count == 1 { return all[0] }
        let picked = all.first { $0.url == selection }
        if listDetail.isNarrow { return listDetail.showsDetail ? picked : nil }
        return picked ?? all.first
    }

    /// Shows a pull request's page, beside the list or in its place.
    func show(_ url: URL) {
        selection = url
        listDetail.showsDetail = true
    }

    /// Lists the pull requests of the chat `taskID`, showing the page of
    /// the one at `url`.
    func show(_ url: URL, of taskID: String) {
        self.taskID = taskID
        show(url)
    }

    /// What a pull request's page reads from GitHub and changes there.
    func model(for pullRequest: PullRequest) -> PullRequestPageModel {
        if let model = models[pullRequest.url] { return model }
        let model = PullRequestPageModel(host: host, url: pullRequest.url)
        models[pullRequest.url] = model
        return model
    }
}

/// What a chat shows beside itself: its tabs, in the order the strip shows
/// them, and the one shown. They show in the inspector, or expanded in the
/// chat's place with the inspector put away. Not saved.
@MainActor
@Observable
final class ChatStage {
    private(set) var tabs: [StageTab] = []
    /// The tab shown; nil shows the inspector's overview of what it can open.
    private(set) var selected: StageTab?
    /// Whether the tabs show in the chat's place rather than the inspector.
    /// Only while one shows: the chat comes back once none does.
    private(set) var isExpanded = false
    /// Expanded, whether the chat shows in its place, from the strip's pinned
    /// Chat tab, rather than the tab selected.
    private(set) var showsChat = false
    /// Whether the inspector shows, while the tabs aren't expanded.
    var showsInspector = true
    /// The chat shows in a card over the tab shown.
    var showsCard = false
    /// The size the card was dragged to; nil sizes it from the chat area.
    var cardSize: CGSize?
    /// The card shows the whole chat rather than only its composer; it
    /// opens again as it was left.
    var cardShowsChat = false
    /// Puts the cursor in the address field of the browser tab just opened.
    private(set) var addressFocus: (tab: ObjectIdentifier, count: Int)?

    /// What was shown before, latest first; nil for the overview.
    @ObservationIgnored private var recent: [StageTab?] = []
    @ObservationIgnored private weak var browsers: BrowserTabs?

    /// Shows a tab, or the overview with nil, bringing the inspector out
    /// when the tabs aren't expanded.
    func select(_ tab: StageTab?) {
        if tab != nil, !isExpanded { showsInspector = true }
        if tab != nil { showsChat = false }
        guard tab != selected else { return }
        recent.removeAll { $0 == selected }
        recent.insert(selected, at: 0)
        show(tab)
    }

    /// Leaves the overview for the tab shown before it; false when none is still open.
    func showLastTab() -> Bool {
        guard selected == nil, let tab = recent.lazy.compactMap({ $0 }).first else { return false }
        select(tab)
        return true
    }

    /// Shows the tabs in the chat's place, with the inspector put away, or
    /// back in the inspector. Only a tab shown expands.
    func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded, !expanded || selected != nil else { return }
        isExpanded = expanded
        showsChat = false
        if expanded {
            showsCard = false
        } else {
            showsInspector = true
        }
    }

    /// Expanded, shows the chat in its place, the strip staying.
    func showChat() {
        guard isExpanded else { return }
        showsChat = true
        showsCard = false
    }

    /// Shows the project's files, changes or commands: the tab that has
    /// them, or a new one after the tab shown.
    func openProjectTab(_ kind: NewTabKind) {
        let tab: StageTab
        if let existing = tabs.first(where: { $0.projectKind == kind }) {
            tab = existing
        } else {
            switch kind {
            case .files: tab = .files(FilesTab())
            case .changes: tab = .changes(ChangesTab())
            case .commands: tab = .commands(CommandsTab())
            case .browser, .simulator, .sideChat: return
            }
            insert(tab)
        }
        select(tab)
    }

    /// Shows a pull request in the Pull Requests tab, or in a new one after
    /// the tab shown.
    func openPullRequest(_ url: URL, of taskID: String, on host: HostClient) {
        let existing = tabs.lazy.compactMap { if case .pullRequests(let tab) = $0 { tab } else { nil } }.first
        let tab = existing ?? PullRequestsTab(host: host, taskID: taskID)
        if existing == nil { insert(.pullRequests(tab)) }
        tab.show(url, of: taskID)
        select(.pullRequests(tab))
    }

    /// Shows a file: the tab that already has it, or a new one after the tab shown.
    func open(_ request: ProjectEditor.Request, in project: Project) {
        let existing = tabs.lazy.compactMap { if case .editor(let tab) = $0, tab.fileURL == request.url { tab } else { nil } }.first
        let tab = existing ?? EditorTab(request.url, project: project)
        if existing == nil {
            tab.onClose = { [weak self, weak tab] in
                if let self, let tab { remove(.editor(tab)) }
            }
            insert(.editor(tab))
        }
        tab.pendingScrollLine = request.scrollLine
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
        case .files(let files):
            // Its file with unsaved changes is shown to ask about them first.
            if let editor = files.editor, editor.isDirty {
                select(tab)
                files.listDetail.showsDetail = true
                editor.onClose = { [weak self, weak files] in
                    if let self, let files { remove(.files(files)) }
                }
                editor.close()
            } else {
                remove(tab)
            }
        case .changes, .commands, .pullRequests:
            remove(tab)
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

    /// The next or previous tab, round and round, with the overview among
    /// them in the inspector, or the chat expanded.
    func cycle(by offset: Int) {
        let all: [StageTab?] = [nil] + tabs
        let index = isExpanded && showsChat ? 0 : all.firstIndex(of: selected) ?? 0
        let next = all[(index + offset + all.count) % all.count]
        if isExpanded, next == nil { showChat() } else { select(next) }
    }

    /// Takes in the chat's browser tabs as they open and close: a new one
    /// goes after the tab shown and, in the inspector, shows, as the agent's
    /// pages do while it works. Expanded, it waits in the strip, leaving the
    /// tab in the chat's place as it is.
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
        if !isExpanded, anchor != selected { select(anchor) }
    }

    /// Takes in the chat's simulators as they join and leave it, as its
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
        if !isExpanded, anchor != selected { select(anchor) }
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

    /// Takes a tab out, showing what was shown before it: another tab or the overview.
    private func remove(_ tab: StageTab) {
        tabs.removeAll { $0 == tab }
        recent.removeAll { $0 == tab }
        guard selected == tab else { return }
        show(recent.isEmpty ? nil : recent.removeFirst())
    }

    private func show(_ tab: StageTab?) {
        selected = tab
        if tab == nil { setExpanded(false) }
        if case .browser(let browser) = tab { browsers?.lastShown = browser }
        if case .simulator(let simulator) = tab { simulator.makeCurrent() }
    }
}
