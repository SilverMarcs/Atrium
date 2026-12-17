import AppKit
import Observation

/// A tab of what a chat shows beside itself, in its inspector or, expanded,
/// in the chat's place: the project's files, changes or commands, the
/// chat's pull requests or subagents, a file, a page of the chat's browser,
/// its side chat, or one of the chat's simulators.
enum StageTab: Identifiable, Equatable {
    case files(FilesTab)
    case changes(ChangesTab)
    case commands(CommandsTab)
    case pullRequests(PullRequestsTab)
    case subagents(SubagentsTab)
    case editor(EditorTab)
    case browser(BrowserTab)
    case sideChat(SideChatTab)
    case simulator(SimulatorTab)

    var id: ObjectIdentifier {
        switch self {
        case .files(let tab): ObjectIdentifier(tab)
        case .changes(let tab): ObjectIdentifier(tab)
        case .commands(let tab): ObjectIdentifier(tab)
        case .pullRequests(let tab): ObjectIdentifier(tab)
        case .subagents(let tab): ObjectIdentifier(tab)
        case .editor(let tab): ObjectIdentifier(tab)
        case .browser(let browser): ObjectIdentifier(browser)
        case .sideChat(let tab): ObjectIdentifier(tab)
        case .simulator(let tab): ObjectIdentifier(tab)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// A chat's side chat in a tab of the chat, as the same chat view: whichever
/// side chat the chat has now, so starting a new one shows in the same tab.
@MainActor
final class SideChatTab {
    let host: HostClient
    /// The chat the side chat asks about, by task ID.
    let parentID: String

    init(host: HostClient, parentID: String) {
        self.host = host
        self.parentID = parentID
    }

    /// The side chat, once its host lists it.
    var item: HostTask? {
        host.tasks?.sideChat(of: parentID).map { HostTask(host: host, task: $0) }
    }
}

/// The project's file tree, with the file picked in it beside it while
/// expanded. In the inspector, the tree and the file take turns.
@MainActor
@Observable
final class FilesTab {
    /// The file picked, in an editor of the tab's own; nil until one is.
    private(set) var editor: EditorTab?
    /// In the inspector, whether the file shows in the tree's place.
    var showsDetail = false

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

/// The project's folders as a list, with the changes of the one picked in
/// it beside it while expanded. In the inspector, the list and the changes
/// take turns; a project with just one folder shows its changes alone.
@MainActor
@Observable
final class ChangesTab {
    /// The folder picked, by its `ProjectFolder.key`; nil until one is.
    private(set) var selection: URL?
    /// In the inspector, whether the folder's changes show in the list's place.
    var showsDetail = false

    /// The folder whose changes the tab shows: the repository the scope is
    /// one of, else the one picked, else the first with something to
    /// commit, push or pull, else the first.
    func shown(in state: GitInspectorState) -> ProjectFolder? {
        let folders = state.listedFolders
        if let checkout = state.scope.repository, let scoped = folders.first(where: { $0.status?.contains(checkout) == true }) {
            return scoped
        }
        return folders.first { $0.key == selection }
            ?? folders.first { $0.status?.isUnsettled == true }
            ?? folders.first
    }

    /// Shows a folder's changes, beside the list or in its place, leaving
    /// another repository's branch or commit for every repository's
    /// uncommitted changes.
    func show(_ key: URL, in state: GitInspectorState) {
        if let status = state.project.scope.folders.first(where: { $0.key == key })?.status, !state.scope.shows(status) {
            state.show(.uncommitted)
        }
        selection = key
        showsDetail = true
    }
}

/// The project's commands and the chat's background shells, with the
/// output of the one picked beside them while expanded. In the inspector,
/// the list and the output take turns.
@MainActor
@Observable
final class CommandsTab {
    /// In the inspector, whether the output shows in the list's place.
    var showsDetail = false
    /// The command sheet the toolbar or a row opened, if any.
    var editing: CommandEditing?
    /// The terminal just opened, whose input takes the keyboard as it shows.
    var focusesInput: UUID?
}

/// The chat's pull requests as a list, with the page of the one picked in
/// it beside it while expanded. In the inspector, the list and the page
/// take turns; a chat with just one shows its page alone.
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
    /// In the inspector, whether the page shows in the list's place; it
    /// opens on a page, or on the list from the + menu.
    var showsDetail = true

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

    /// The pull request whose page the tab shows: the one picked, or the
    /// first while none is.
    var shown: PullRequest? {
        let all = pullRequests
        return all.first { $0.url == selection } ?? all.first
    }

    /// Shows a pull request's page, beside the list or in its place.
    func show(_ url: URL) {
        selection = url
        showsDetail = true
    }

    /// Lists the pull requests of the chat `taskID`, showing the page of
    /// the one at `url`, or in the inspector the list without one.
    func show(_ url: URL?, of taskID: String) {
        self.taskID = taskID
        if let url { show(url) } else { showsDetail = false }
    }

    /// What a pull request's page reads from GitHub and changes there.
    func model(for pullRequest: PullRequest) -> PullRequestPageModel {
        if let model = models[pullRequest.url] { return model }
        let model = PullRequestPageModel(host: host, pullRequest: pullRequest)
        models[pullRequest.url] = model
        return model
    }
}

/// The chat's subagents as a list, with the chat of the one picked in it
/// beside it while expanded. In the inspector, the list and the chat take
/// turns; a chat with just one subagent shows its chat alone.
@MainActor
@Observable
final class SubagentsTab {
    /// The chat's host, which its subagents are on too.
    let host: HostClient
    /// Whose subagents it lists.
    let parentID: String
    /// The subagent picked, by task ID; nil until one is.
    private(set) var selection: String?
    /// Whether the inspector shows the selected chat in place of the list.
    var showsDetail = false

    init(host: HostClient, parentID: String) {
        self.host = host
        self.parentID = parentID
    }

    /// The chat whose subagents it lists, once its host lists it.
    var parent: HostTask? { host.task(parentID).map { HostTask(host: host, task: $0) } }

    /// The subagents as the chat has them now.
    var subagents: [WireTask] { parent?.subagents ?? [] }

    /// Whether the list shows: not for a chat with only one subagent.
    var showsList: Bool { subagents.count > 1 }

    /// The subagent whose chat the tab shows: the one picked, or the first
    /// while none is.
    var shown: HostTask? {
        let all = subagents
        return (all.first { $0.id == selection } ?? all.first).map { HostTask(host: host, task: $0) }
    }

    /// Shows a subagent's chat, beside the list or in its place.
    func show(_ id: String) {
        selection = id
        showsDetail = true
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
            case .pullRequests, .browser, .simulator, .sideChat: return
            }
            insert(tab)
        }
        select(tab)
    }

    /// Shows a chat's pull requests in the Pull Requests tab, or in a new
    /// one after the tab shown: the page of the one at `url`, else the list.
    func openPullRequests(of taskID: String, on host: HostClient, showing url: URL? = nil) {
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
                files.showsDetail = true
                editor.onClose = { [weak self, weak files] in
                    if let self, let files { remove(.files(files)) }
                }
                editor.close()
            } else {
                remove(tab)
            }
        case .changes, .commands, .pullRequests, .subagents:
            remove(tab)
        case .sideChat:
            // The chat itself stays, for the next time it's opened.
            remove(tab)
        case .simulator(let simulator):
            remove(tab)
            simulator.close()
        }
    }

    /// The chat's simulator tabs, in the strip's order.
    var simulators: [SimulatorTab] {
        tabs.compactMap { if case .simulator(let tab) = $0 { tab } else { nil } }
    }

    /// Opens a tab to choose a simulator in, after the tab shown.
    func openSimulator(_ tab: SimulatorTab) {
        insert(.simulator(tab))
        select(.simulator(tab))
    }

    /// Shows a chat's side chat: the tab that already has it, or a new one after the tab shown.
    func openSideChat(of parentID: String, on host: HostClient) {
        let existing = tabs.first { if case .sideChat(let tab) = $0 { tab.parentID == parentID } else { false } }
        let tab = existing ?? .sideChat(SideChatTab(host: host, parentID: parentID))
        if existing == nil { insert(tab) }
        select(tab)
    }

    /// Opens the chat's Subagents tab on the list or a specific subagent.
    func openSubagents(of parentID: String, on host: HostClient, showing id: String?) {
        let existing = tabs.lazy.compactMap { if case .subagents(let tab) = $0 { tab } else { nil } }.first
        let tab = existing ?? SubagentsTab(host: host, parentID: parentID)
        if existing == nil { insert(.subagents(tab)) }
        if let id { tab.show(id) } else { tab.showsDetail = false }
        select(.subagents(tab))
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

    /// Takes in the chat's simulators as T3 opens and closes them, such as
    /// the agent's, as its pages do. A tab still choosing or opening its
    /// simulator stays, and so does one whose simulator shut down.
    func sync(simulators sessions: [T3DeviceSession], host: HostClient, taskID: String) {
        let open = Set(sessions.map { T3Device.key($0.hostId, $0.deviceId) })
        for tab in simulators where tab.isStreaming {
            guard let device = tab.device, !open.contains(device.key) else { continue }
            if device.booted { remove(.simulator(tab)) } else { tab.detach() }
        }
        var anchor = selected
        for session in sessions {
            let key = T3Device.key(session.hostId, session.deviceId)
            guard let device = host.devices?.devices.first(where: { $0.key == key }) else { continue }
            if let tab = simulators.first(where: { $0.device?.key == key }) {
                if !tab.isStreaming, !tab.isChangingPower { tab.attach(session, device: device) }
                continue
            }
            let tab = SimulatorTab(host, taskID: taskID)
            tab.attach(session, device: device)
            insert(.simulator(tab), after: anchor)
            anchor = .simulator(tab)
        }
        if !isExpanded, anchor != selected { select(anchor) }
    }

    func focusAddress(of browser: BrowserTab) {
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
    }
}
