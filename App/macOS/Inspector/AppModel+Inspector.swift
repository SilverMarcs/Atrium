import SwiftUI

struct ChatInspectorState: Codable, Equatable {
    private static let defaultsKey = "chatInspectorStates"

    var isPresented = true
    var tab: InspectorTab = .files
    /// The browser tab shows over the whole chat, in place of the inspector. Not saved.
    var browserFillsChat = false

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
            // Only what's saved: not whether the browser shows over the chat.
            let changesSaved = old.isPresented != newValue.isPresented || old.tab != newValue.tab
            if changesSaved, !TaskDraft.isDraftID(chat.taskID) { ChatInspectorState.save(inspectorByChat) }
        }
    }

    /// The chat's browser shows over the whole chat, in place of the inspector.
    var inspectorFillsChat: Bool {
        let state = inspectorState
        guard state.isPresented, state.browserFillsChat, let project = selectedProject else { return false }
        return inspectorTab(for: project) == .browser
    }

    var showingInspector: Bool {
        get { inspectorState.isPresented }
        set {
            inspectorState.isPresented = newValue
            // Hiding it ends the browser showing over the chat, so showing it again shows the inspector.
            if !newValue { inspectorState.browserFillsChat = false }
        }
    }

    /// The inspector column itself, which the browser over the chat takes the
    /// place of. SwiftUI writes back false when the browser takes its place,
    /// which isn't the inspector being closed.
    var showingInspectorColumn: Bool {
        get { showingInspector && !inspectorFillsChat }
        set { if !inspectorFillsChat { showingInspector = newValue } }
    }

    /// The inspector button: with the browser over the chat, puts it back in
    /// the inspector; otherwise shows or hides the inspector.
    func toggleInspector() {
        if inspectorFillsChat {
            inspectorState.browserFillsChat = false
        } else {
            showingInspector.toggle()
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
        // The browser stays over the chat when shown again, such as when the agent opens a page.
        inspectorState = ChatInspectorState(isPresented: true, tab: tab,
                                            browserFillsChat: tab == .browser && inspectorState.browserFillsChat)
    }

    /// The tab the inspector shows for a project: Files in place of the
    /// browser or simulator for a chat on another host.
    func inspectorTab(for project: Project) -> InspectorTab {
        let tab = inspectorState.tab
        return tab.isOnThisMac && !project.isLocal ? .files : tab
    }

    /// Opens a tab that shows something of a chat's, such as its browser or
    /// simulator, when that chat is on screen.
    func showInspector(_ tab: InspectorTab, for taskID: String) {
        guard let hostID = localHost?.id, inspectorChat == TaskRef(hostID: hostID, taskID: taskID) else { return }
        showInspector(tab)
    }

    /// Opens a web page, or an HTML file on this Mac, in the chat's browser
    /// and brings the inspector's tab to the front. Nil
    /// for a chat that can't show one there: one on another host, or with no
    /// project and so no inspector.
    func browse(in item: HostTask?) -> ((URL) -> Void)? {
        guard let item, item.host.isLocal, item.task.workspaceID != nil else { return nil }
        let taskID = item.task.id
        return { [weak self] url in
            guard let self else { return }
            let browser = browsers.browserOpening(for: taskID)
            showInspector(.browser, for: taskID)
            Task { try? await browser.open(url) }
        }
    }
}
