import SwiftUI

struct ChatInspectorState: Codable, Equatable {
    private static let defaultsKey = "chatInspectorStates"

    var isPresented = true
    var tab: InspectorTab = .files
    /// The chat's browser shows in the chat area, in the chat's place. Not saved.
    var browserInChat = false
    /// The browser moved to the chat area hid the inspector, until the user
    /// shows or hides it themselves. Not saved: the inspector is saved as
    /// it'll be once the browser leaves the chat area.
    var hiddenForBrowser = false
    /// The chat shows in a card over the browser in the chat area. Not saved.
    var chatOverBrowser = false

    private enum CodingKeys: String, CodingKey { case isPresented, tab }

    static func loadSaved(from defaults: UserDefaults = .standard) -> [TaskRef: Self] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [:] }
        return (try? PropertyListDecoder().decode([TaskRef: Self].self, from: data)) ?? [:]
    }

    static func save(_ states: [TaskRef: Self], to defaults: UserDefaults = .standard) {
        let conversations = states.filter { !TaskDraft.isDraftID($0.key.taskID) }
        if let data = try? PropertyListEncoder().encode(conversations) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}

extension AppModel {
    private var inspectorChat: TaskRef? { selectedTask?.id ?? selection }

    var inspectorState: ChatInspectorState {
        get {
            guard let chat = inspectorChat else { return inspectorWithoutChat }
            return inspectorByChat[chat] ?? ChatInspectorState()
        }
        set {
            guard newValue != inspectorState else { return }
            guard let chat = inspectorChat else {
                inspectorWithoutChat = newValue
                return
            }
            let old = inspectorState
            inspectorByChat[chat] = newValue
            // Only what's saved: not whether the browser shows in the chat area.
            let changesSaved = old.isPresented != newValue.isPresented || old.tab != newValue.tab
            if changesSaved, !TaskDraft.isDraftID(chat.taskID) { ChatInspectorState.save(inspectorByChat) }
        }
    }

    /// The chat's browser shows in the chat area, in the chat's place. Only
    /// chats on this Mac have a browser, while Settings leaves it on.
    var showsBrowserInChat: Bool {
        inspectorState.browserInChat && selectedProject.map { offers(.browser, in: $0) } == true
    }

    /// Moves the chat's browser to the chat area, hiding the inspector, or
    /// back to the inspector's tab, showing the inspector again if it showed before.
    func showBrowser(inChat: Bool) {
        var state = inspectorState
        state.browserInChat = inChat
        state.hiddenForBrowser = inChat
        state.chatOverBrowser = false
        if !inChat { state.tab = .browser }
        inspectorState = state
    }

    /// The chat in a card over the browser in the chat area, with its
    /// timeline and composer as they are in its place.
    var showsChatOverBrowser: Bool {
        get { showsBrowserInChat && inspectorState.chatOverBrowser }
        set { inspectorState.chatOverBrowser = newValue }
    }

    /// Hidden while the browser it hid shows in the chat area; shown again,
    /// if it was, once the browser leaves it or Settings turns it off.
    var showingInspector: Bool {
        get { inspectorState.isPresented && !(inspectorState.hiddenForBrowser && showsBrowserInChat) }
        set {
            // SwiftUI writes the value it just read back into `.inspector(isPresented:)`.
            guard newValue != showingInspector else { return }
            var state = inspectorState
            state.isPresented = newValue
            state.hiddenForBrowser = false
            inspectorState = state
        }
    }

    /// Carries the presentation across the new chat's first prompt.
    func transferInspector(from draft: TaskRef, to task: TaskRef) {
        if let state = inspectorByChat.removeValue(forKey: draft), inspectorByChat[task] == nil {
            inspectorByChat[task] = state
            ChatInspectorState.save(inspectorByChat)
        }
        InspectorWidthMemory.transfer(from: draft, to: task)
    }

    /// Shows a tool in the current chat.
    func showInspector(_ tab: InspectorTab, in project: Project? = nil) {
        if let project, project !== selectedProject { return }
        // The browser stays in the chat area whichever tab the inspector shows.
        var state = inspectorState
        state.isPresented = true
        state.hiddenForBrowser = false
        state.tab = tab
        inspectorState = state
    }

    /// Whether Settings → Integrations leaves a tab's tools on: the browser
    /// and simulator leave the inspector when theirs are off.
    func isInspectorTabEnabled(_ tab: InspectorTab) -> Bool {
        switch tab {
        case .browser: integrationSettings.isBrowserEnabled
        case .simulator: integrationSettings.isSimulatorEnabled
        case .files, .git, .search, .commands: true
        }
    }

    /// Whether the inspector offers a tab for a project: the browser and
    /// simulator are this Mac's, so a project on another host doesn't get them.
    func offers(_ tab: InspectorTab, in project: Project) -> Bool {
        isInspectorTabEnabled(tab) && (project.isLocal || !tab.isOnThisMac)
    }

    /// The tabs the picker offers for a project.
    func inspectorTabs(for project: Project) -> [InspectorTab] {
        InspectorTab.shown.filter { offers($0, in: project) }
    }

    /// The tab the inspector shows for a project: Files in place of one it
    /// doesn't offer.
    func inspectorTab(for project: Project) -> InspectorTab {
        let tab = inspectorState.tab
        return offers(tab, in: project) ? tab : .files
    }

    /// Opens a tab that shows something of a chat's, such as its browser or
    /// simulator, when that chat is on screen.
    func showInspector(_ tab: InspectorTab, for taskID: String) {
        guard let hostID = localHost?.id, inspectorChat == TaskRef(hostID: hostID, taskID: taskID) else { return }
        // The browser in the chat area is already in front.
        if tab == .browser, showsBrowserInChat { return }
        showInspector(tab)
    }

    /// Opens a web page, or an HTML file on this Mac, in a new tab of the
    /// chat's browser and brings it to the front: the inspector's tab, unless it shows in
    /// the chat area; in the default browser while Settings turns the chat's
    /// browser off. Nil for a chat that can't show one there: one on another
    /// host, or with no project and so no inspector.
    func browse(in item: HostTask?) -> ((URL) -> Void)? {
        guard let item, item.host.isLocal, item.task.workspaceID != nil else { return nil }
        let taskID = item.task.id
        return { [weak self] url in
            guard let self else { return }
            guard isInspectorTabEnabled(.browser) else {
                NSWorkspace.shared.open(url)
                return
            }
            // A tab of its own, so a page the agent is on stays put.
            let browser = browsers.newTab(for: taskID)
            showInspector(.browser, for: taskID)
            Task { try? await browser.open(url) }
        }
    }
}
