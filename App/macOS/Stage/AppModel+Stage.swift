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

    /// What the + can open for the chat on screen: nothing in a subagent's or
    /// side chat's own view, as either is a tab of the chat it works for.
    var newTabKinds: [NewTabKind] {
        guard let item = selectedTask, !item.task.isSubagent, !item.task.isSideChat else { return [] }
        return NewTabKind.allCases.filter { kind in
            switch kind {
            case .browser: canBrowse
            case .sideChat: canOpenSideChat
            }
        }
    }

    func openNewTab(_ kind: NewTabKind) {
        switch kind {
        case .browser: newBrowserTab()
        case .sideChat: openSideChat()
        }
    }

    /// Opens an empty page after the tab shown, with the cursor in its address.
    func newBrowserTab() {
        guard canBrowse, let item = selectedTask else { return }
        let browser = browsers.newTab(for: item.task.id)
        show(browser)
        chatStage?.focusAddress(of: browser)
    }

    /// Whether the chat on screen has a side chat, or can start one. A side
    /// chat has none of its own.
    var canOpenSideChat: Bool {
        guard let item = selectedTask, !item.task.isSideChat else { return false }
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

    /// Shows one of the chat's subagents in a tab, so the chat it works for
    /// stays a click away; the sidebar and alerts still open it in full.
    func openSubagent(_ ref: TaskRef) {
        guard let item = selectedTask, ref.hostID == item.host.id, let stage = stageOpening() else { return }
        stage.openChat(.subagent(ref.taskID), on: item.host)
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
