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

    /// T3 previews and devices need a thread on the selected server.
    var canBrowse: Bool {
        selectedTask.map(canBrowse(in:)) == true
    }

    private func canBrowse(in item: HostTask) -> Bool {
        item.task.workspaceID != nil && !TaskDraft.isDraftID(item.task.id)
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
            case .browser, .simulator: canBrowse
            case .sideChat: canOpenSideChat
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

    /// Opens a tab to choose a simulator in, after the tab shown.
    func newSimulatorTab() {
        guard canBrowse, let item = selectedTask else { return }
        stageOpening()?.openSimulator(SimulatorTab(item.host, taskID: item.task.id))
    }

    /// Shows the chat's simulator: the tab selected, or the last one in the
    /// strip, or a new one to choose it in.
    func showSimulatorTab() {
        if case .simulator(let tab) = chatStage?.selected {
            chatStage?.select(.simulator(tab))
        } else if let tab = chatStage?.simulators.last {
            chatStage?.select(.simulator(tab))
        } else {
            newSimulatorTab()
        }
    }

    /// Shows a simulator in a tab: in place of the one it showed, or the
    /// tab that already shows it.
    func show(_ device: T3Device, in tab: SimulatorTab) {
        guard tab.device?.key != device.key else { return }
        if let stage = chatStage, let other = stage.simulators.first(where: { $0.device?.key == device.key }) {
            stage.close(.simulator(tab))
            stage.select(.simulator(other))
        } else {
            tab.show(device)
        }
    }

    /// The simulators T3 has open in the chat on screen.
    var simulatorSessions: [T3DeviceSession] {
        guard canBrowse, let item = selectedTask else { return [] }
        return item.host.devices?.sessions.filter { $0.threadId == item.task.id } ?? []
    }

    /// Follows the chat's simulators as they join and leave it, such as the
    /// agent's, which join the strip without taking the place of the tab shown.
    func syncStageSimulators() {
        guard let item = selectedTask else { return }
        let sessions = simulatorSessions
        guard let stage = sessions.isEmpty ? chatStage : stageOpening() else { return }
        stage.sync(simulators: sessions, host: item.host, taskID: item.task.id)
    }

    /// Opens an empty page after the tab shown, with the cursor in its address.
    func newBrowserTab() {
        guard canBrowse, let item = selectedTask else { return }
        let browser = item.host.browsers.newTab(for: item.task.id, on: item.host)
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

    func browse(in item: HostTask?) -> ((URL) -> Void)? {
        guard let item, item.task.workspaceID != nil else { return nil }
        return { [weak self] url in
            guard let self else { return }
            guard canBrowse(in: item) else {
                NSWorkspace.shared.open(url)
                return
            }
            // A tab of its own, so a page the agent is on stays put.
            let browser = item.host.browsers.newTab(for: item.task.id, on: item.host)
            if selectedTask?.id == item.id { show(browser) }
            browser.open(url)
        }
    }

    /// Follows the chat's browser tabs as they open and close, such as the
    /// agent's, which join the strip without taking the place of the tab shown.
    func syncStageBrowsers() {
        guard let item = selectedTask else { return }
        let tabs = canBrowse(in: item) ? item.host.browsers.tabs(for: item.task.id) : nil
        guard let stage = tabs == nil ? chatStage : stageOpening() else { return }
        stage.sync(tabs)
    }

    /// Shows a page the user just opened.
    private func show(_ browser: BrowserTab) {
        guard let item = selectedTask, let stage = stageOpening() else { return }
        stage.sync(item.host.browsers.tabs(for: item.task.id))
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
