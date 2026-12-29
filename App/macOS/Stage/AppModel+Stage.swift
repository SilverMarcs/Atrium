import AppKit

extension AppModel {
    /// What the chat on screen shows beside itself, once it has shown anything.
    var chatStage: ChatStage? { selectedTask.flatMap { stages[$0.id] } }

    /// The chat on screen's tabs, wherever they show.
    var stageTabs: [StageTab] { chatStage?.tabs ?? [] }

    /// The tab shown, in the inspector or expanded; nil for the overview.
    var selectedStageTab: StageTab? { chatStage?.selected }

    /// The tab shown in the chat's place, expanded; nil while the chat shows there.
    var shownStageTab: StageTab? {
        guard let stage = chatStage, stage.isExpanded, !stage.showsChat else { return nil }
        return stage.selected
    }

    /// The tab the inspector shows; nil for its overview, or while the
    /// inspector is away, so the tab's toolbar items and page go with it.
    var inspectorStageTab: StageTab? { showingInspector ? chatStage?.selected : nil }

    /// The tab on screen: expanded in the chat's place, or in the inspector while it shows.
    var visibleStageTab: StageTab? { shownStageTab ?? inspectorStageTab }

    /// Whether the inspector shows its overview.
    var showsStageOverview: Bool { showingInspector && selectedStageTab == nil }

    /// Shows the inspector's overview, or leaves it for the last tab shown,
    /// putting the inspector away when none is still open.
    func toggleStageOverview() {
        if showsStageOverview {
            if chatStage?.showLastTab() != true { showingInspector = false }
        } else {
            chatStage?.select(nil)
            showingInspector = true
        }
    }

    /// Whether the chat on screen's tabs show in its place, with the inspector away.
    var isStageExpanded: Bool {
        get { chatStage?.isExpanded == true }
        set { chatStage?.setExpanded(newValue) }
    }

    /// Whether the chat on screen can open pages: only chats on this Mac
    /// have a browser, while Settings leaves it on.
    var canBrowse: Bool {
        selectedTask.map(canBrowse(in:)) == true
    }

    private func canBrowse(in item: HostTask) -> Bool {
        item.host.isLocal && item.task.workspaceID != nil && integrationSettings.isBrowserEnabled
    }

    /// The chat in a card over the tab shown, with its timeline and composer
    /// as they are in its place.
    var showsChatOverStage: Bool {
        get { shownStageTab != nil && chatStage?.showsCard == true }
        set { chatStage?.showsCard = newValue }
    }

    /// The size the chat on screen's card was dragged to, kept while the
    /// app runs; nil sizes it from the chat area.
    var chatCardSize: CGSize? {
        get { chatStage?.cardSize }
        set { chatStage?.cardSize = newValue }
    }

    /// Whether the chat on screen's card shows the whole chat; only its
    /// composer otherwise.
    var chatCardShowsChat: Bool {
        get { chatStage?.cardShowsChat == true }
        set { chatStage?.cardShowsChat = newValue }
    }

    /// Shows a file in a tab of the chat it was opened from: the one on
    /// screen, as long as it's that chat's project's.
    func open(_ request: ProjectEditor.Request, from project: Project) {
        guard project === selectedProject, let stage = stageOpening() else { return }
        stage.open(request, in: project)
    }

    /// What the overview and the + can open for the chat on screen.
    var newTabKinds: [NewTabKind] {
        NewTabKind.allCases.filter { kind in
            switch kind {
            case .files, .changes, .commands: selectedProject != nil
            case .pullRequests: selectedTask?.task.pullRequests.isEmpty == false
            case .browser: canBrowse
            case .sideChat: canOpenSideChat
            case .simulator: canOpenSimulator
            }
        }
    }

    func openNewTab(_ kind: NewTabKind) {
        switch kind {
        case .files, .changes, .commands:
            guard selectedProject != nil else { return }
            stageOpening()?.openProjectTab(kind)
        case .pullRequests:
            guard let item = selectedTask, !item.task.pullRequests.isEmpty else { return }
            stageOpening()?.openPullRequests(of: item.task.id, on: item.host)
        case .browser: newBrowserTab()
        case .sideChat: openSideChat()
        case .simulator: newSimulatorTab()
        }
    }

    /// Shows one of a project's tools in a tab, as long as it's the chat on screen's project.
    func openProjectTab(_ kind: NewTabKind, in project: Project) {
        guard project === selectedProject else { return }
        openNewTab(kind)
    }

    /// Shows one of the chat on screen's repositories in the Changes tab.
    func openChanges(of repository: GitRepositoryStatus) {
        openNewTab(.changes)
        if case .changes(let tab) = selectedStageTab, let state = selectedProject?.git {
            tab.show(repository.mainRepositoryURL, in: state)
        }
    }

    /// Shows the Commands tab with the selected command's output, in the
    /// list's place in the inspector.
    func showCommandOutput(in project: Project) {
        openProjectTab(.commands, in: project)
        if case .commands(let tab) = selectedStageTab, project.selectedCommand != nil {
            tab.showsDetail = true
        }
    }

    /// Shows a pull request of the chat on screen, or of one shown with it
    /// such as its side chat, in the Pull Requests tab.
    func openPullRequest(_ pullRequest: PullRequest, of item: HostTask) {
        stageOpening()?.openPullRequests(of: item.task.id, on: item.host, showing: pullRequest.url)
    }

    // MARK: - Simulators

    /// Whether the chat on screen can show simulators: one on this Mac,
    /// while Settings leaves them on, in a project with an app that runs in
    /// one, or a chat already showing one.
    var canOpenSimulator: Bool {
        guard let item = selectedTask, item.host.isLocal, item.task.workspaceID != nil,
              integrationSettings.isSimulatorEnabled else { return false }
        if simulators.shown[item.task.id] != nil { return true }
        return selectedProject.flatMap { simulatorProjects[$0.workspace?.folders ?? []] } == true
    }

    /// Opens a tab to choose a simulator in, after the tab shown.
    func newSimulatorTab() {
        guard canOpenSimulator, let item = selectedTask else { return }
        stageOpening()?.openSimulator(SimulatorTab(udid: nil, in: item.task.id, of: simulators))
    }

    /// Shows the chat's simulator: the tab shown last, or a new one to choose it in.
    func showSimulatorTab() {
        guard canOpenSimulator, let item = selectedTask, let stage = stageOpening() else { return }
        // The one selected, brought into view.
        if case .simulator(let tab) = stage.selected { return stage.select(.simulator(tab)) }
        let latest = simulators.shown[item.task.id]?.last
        stage.openSimulator(SimulatorTab(udid: latest, in: item.task.id, of: simulators))
    }

    /// Shows a simulator in a tab: in place of the one it showed, or the
    /// tab that already shows it.
    func show(simulator udid: String, in tab: SimulatorTab) {
        if let stage = chatStage, let other = stage.simulatorTab(udid), other !== tab {
            stage.close(.simulator(tab))
            stage.select(.simulator(other))
        } else {
            tab.show(udid)
        }
    }

    /// Follows the chat's simulators as they join and leave it, such as the
    /// agent's, which join the strip without taking the place of the tab shown.
    /// Their tabs leave while Settings turns simulators off, and come back after.
    func syncStageSimulators() {
        guard let item = selectedTask else { return }
        let taskID = item.task.id
        let udids = item.host.isLocal && integrationSettings.isSimulatorEnabled ? simulators.shown[taskID] ?? [] : []
        guard let stage = udids.isEmpty ? chatStage : stageOpening() else { return }
        stage.sync(simulators: udids) { SimulatorTab(udid: $0, in: taskID, of: simulators) }
    }

    /// Looks once at what a project on this Mac holds, for whether its
    /// chats offer simulators.
    func detectSimulatorApp(in project: Project) async {
        guard project.isLocal, let folders = project.workspace?.folders, simulatorProjects[folders] == nil else { return }
        guard let hasApp = await simulators.hasApp(in: folders) else { return }
        simulatorProjects[folders] = hasApp
    }

    /// Opens an empty page after the tab shown, with the cursor in its address.
    func newBrowserTab() {
        guard canBrowse, let item = selectedTask else { return }
        let browser = browsers.newTab(for: item.task.id)
        show(browser)
        chatStage?.focusAddress(of: browser)
    }

    /// Whether the chat on screen has a side chat, or can start one.
    var canOpenSideChat: Bool {
        guard let item = selectedTask else { return false }
        return item.sideChat != nil || item.task.actions.contains(.sideChat)
    }

    /// Shows the chat's side chat in a tab, starting it first when there's
    /// none, as the agent's own side chat does: a fork that sees the chat so far.
    func openSideChat() {
        guard canOpenSideChat, let item = selectedTask, let stage = stageOpening() else { return }
        let parentID = item.task.id
        if item.sideChat != nil {
            stage.openSideChat(of: parentID, on: item.host)
        } else {
            item.host.startSideChat(about: parentID) { _ in stage.openSideChat(of: parentID, on: item.host) }
        }
    }

    /// Select a lone subagent so its chat stays visible if another starts.
    func openSubagents() {
        guard let item = selectedTask else { return }
        let agents = item.subagents
        guard let first = agents.first else { return }
        stageOpening()?.openSubagents(of: item.task.id, on: item.host, showing: agents.count == 1 ? first.id : nil)
    }

    /// Shows a side chat in its tab, or a subagent in the Subagents tab, of
    /// the chat on screen, the one it works for: they never show on their own.
    func showInTab(_ child: HostTask) {
        guard let parent = child.parent, let stage = stageOpening() else { return }
        if child.task.isSideChat {
            stage.openSideChat(of: parent.id, on: child.host)
        } else {
            stage.openSubagents(of: parent.id, on: child.host, showing: child.task.id)
        }
    }

    /// Opens a web page, or an HTML file on this Mac, in a new tab of the
    /// chat's browser and shows it; in the default browser while Settings
    /// turns the chat's browser off. Nil for a chat that can't show one: one
    /// on another host, or with no project.
    func browse(in item: HostTask?) -> ((URL) -> Void)? {
        guard let chat = item.flatMap(browsingChat) else { return nil }
        return { [weak self] url in
            guard let self else { return }
            guard openInNewTab(url, of: chat) == nil else { return }
            if url.isFileURL { mac.openInDefaultApp(url) } else { NSWorkspace.shared.open(url) }
        }
    }

    /// Whether a page an agent showed in `item` can open in its chat's browser.
    func canOpenPages(from item: HostTask) -> Bool {
        browsingChat(for: item).map(canBrowse(in:)) == true
    }

    /// Shows a page an agent showed, saved as a file, in a new tab of its
    /// chat's browser, expanded in the chat's place; false while the chat
    /// has no browser.
    func openPage(_ file: URL, from item: HostTask) -> Bool {
        guard let chat = browsingChat(for: item), openInNewTab(file, of: chat) != nil else { return false }
        if selectedTask?.id == chat.id { isStageExpanded = true }
        return true
    }

    /// The chat whose browser `item`'s links and pages open in: its own, or
    /// for a side chat or subagent, the chat it works for, whose tabs show
    /// it. Nil for a chat that can't have one: one on another host, or with no project.
    private func browsingChat(for item: HostTask) -> HostTask? {
        let chat = item.parent.map { HostTask(host: item.host, task: $0) } ?? item
        return chat.host.isLocal && chat.task.workspaceID != nil ? chat : nil
    }

    /// Opens a page in a new tab of the chat's browser, shown while the chat
    /// is on screen; nil while Settings turns the browser off.
    private func openInNewTab(_ url: URL, of chat: HostTask) -> BrowserTab? {
        guard canBrowse(in: chat) else { return nil }
        // A tab of its own, so a page the agent is on stays put.
        let browser = browsers.newTab(for: chat.task.id, opening: url)
        if selectedTask?.id == chat.id { show(browser) }
        return browser
    }

    /// Follows the chat's browser tabs as they open and close, such as the
    /// agent's, which join the strip without taking the place of the tab shown.
    func syncStageBrowsers() {
        guard let item = selectedTask else { return }
        let tabs = canBrowse(in: item) ? browsers.tabs(for: item.task.id) : nil
        guard let stage = tabs == nil ? chatStage : stageOpening() else { return }
        stage.sync(tabs)
    }

    /// Shows a page the user just opened.
    private func show(_ browser: BrowserTab) {
        guard let item = selectedTask, let stage = stageOpening() else { return }
        stage.sync(browsers.tabs(for: item.task.id))
        stage.select(.browser(browser))
    }

    /// The chat on screen's stage, made when it has none.
    func stageOpening() -> ChatStage? {
        guard let chat = selectedTask?.id else { return nil }
        if let stage = stages[chat] { return stage }
        let stage = ChatStage()
        stages[chat] = stage
        return stage
    }
}
