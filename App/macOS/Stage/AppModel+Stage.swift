import AppKit

extension AppModel {
    /// What the chat on screen's area holds besides the chat, once it has held anything.
    var chatStage: ChatStage? { selectedTask.flatMap { stages[$0.id] } }

    /// The tabs the chat area's strip shows after the chat.
    var stageTabs: [StageTab] { chatStage?.tabs ?? [] }

    /// The tab shown in the chat's place; nil while the chat shows there.
    var shownStageTab: StageTab? { chatStage?.selected }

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

    /// Shows a file or diff in the chat area of the chat it was opened from:
    /// the one on screen, as long as it's that chat's project's.
    func open(_ request: ProjectEditor.Request, from project: Project) {
        guard project === selectedProject, let stage = stageOpening() else { return }
        stage.open(request, in: project)
    }

    /// Shows a tab of the chat area, or the chat with nil.
    func showStageTab(_ tab: StageTab?) {
        chatStage?.select(tab)
    }

    /// What the + can open for the chat on screen.
    var newTabKinds: [NewTabKind] {
        NewTabKind.allCases.filter { kind in
            switch kind {
            case .browser: canBrowse
            case .sideChat: canOpenSideChat
            case .simulator: canOpenSimulator
            }
        }
    }

    func openNewTab(_ kind: NewTabKind) {
        switch kind {
        case .browser: newBrowserTab()
        case .sideChat: openSideChat()
        case .simulator: newSimulatorTab()
        }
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
        if case .simulator = stage.selected { return }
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
        simulatorProjects[folders] = await Task.detached(priority: .utility) {
            SimulatorProjects.runInSimulator(folders: folders)
        }.value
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
        let source = ChatTab.Source.sideChat(of: item.task.id)
        if item.sideChat != nil {
            stage.openChat(source, on: item.host)
        } else {
            item.host.startSideChat(about: item.task.id) { _ in stage.openChat(source, on: item.host) }
        }
    }

    /// Shows a subagent or side chat in a tab of the chat on screen, the one
    /// it works for: they never show on their own.
    func showInTab(_ child: HostTask) {
        guard let parent = child.parent, let stage = stageOpening() else { return }
        let source: ChatTab.Source = child.task.isSideChat ? .sideChat(of: parent.id) : .subagent(child.task.id)
        stage.openChat(source, on: child.host)
    }

    /// Opens a web page, or an HTML file on this Mac, in a new tab of the
    /// chat's browser and shows it; in the default browser while Settings
    /// turns the chat's browser off. Nil for a chat that can't show one: one
    /// on another host, or with no project.
    func browse(in item: HostTask?) -> ((URL) -> Void)? {
        guard let item, item.host.isLocal, item.task.workspaceID != nil else { return nil }
        return { [weak self] url in
            guard let self else { return }
            guard canBrowse(in: item) else {
                NSWorkspace.shared.open(url)
                return
            }
            // A tab of its own, so a page the agent is on stays put.
            let browser = browsers.newTab(for: item.task.id)
            if selectedTask?.id == item.id { show(browser) }
            Task { try? await browser.open(url) }
        }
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
    private func show(_ browser: AgentBrowser) {
        guard let item = selectedTask, let stage = stageOpening() else { return }
        stage.sync(browsers.tabs(for: item.task.id))
        stage.select(.browser(browser))
    }

    /// The chat on screen's stage, made when it has none.
    private func stageOpening() -> ChatStage? {
        guard let chat = selectedTask?.id else { return nil }
        if let stage = stages[chat] { return stage }
        let stage = ChatStage()
        stages[chat] = stage
        return stage
    }
}
