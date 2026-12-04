import SwiftUI

/// Whether a chat shows its inspector and which tab, kept while the app
/// runs: each chat opens as it was left, and every chat starts afresh at launch.
struct ChatInspectorState: Equatable {
    var isPresented = true
    var tab: InspectorTab = .files
    /// The chat has shown its Simulator tab, so it keeps it whatever its project holds.
    var hasShownSimulator = false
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
            inspectorByChat[chat] = newValue
        }
    }

    var showingInspector: Bool {
        get { inspectorState.isPresented }
        set { inspectorState.isPresented = newValue }
    }

    /// Carries the presentation across the new chat's first prompt.
    func transferInspector(from draft: TaskRef, to task: TaskRef) {
        if let state = inspectorByChat.removeValue(forKey: draft), inspectorByChat[task] == nil {
            inspectorByChat[task] = state
        }
        InspectorWidthMemory.transfer(from: draft, to: task)
        if let stage = stages.removeValue(forKey: draft), stages[task] == nil { stages[task] = stage }
    }

    /// Shows a tool in the current chat.
    func showInspector(_ tab: InspectorTab, in project: Project? = nil) {
        if let project, project !== selectedProject { return }
        var state = inspectorState
        state.isPresented = true
        state.tab = tab
        if tab == .simulator { state.hasShownSimulator = true }
        inspectorState = state
    }

    /// Whether Settings → Integrations leaves a tab's tools on: the
    /// simulator leaves the inspector when its are off.
    func isInspectorTabEnabled(_ tab: InspectorTab) -> Bool {
        switch tab {
        case .simulator: integrationSettings.isSimulatorEnabled
        case .files, .git, .search, .commands: true
        }
    }

    /// Whether the inspector offers a tab for a project: the simulator is
    /// this Mac's, so a project on another host doesn't get it.
    func offers(_ tab: InspectorTab, in project: Project) -> Bool {
        guard isInspectorTabEnabled(tab), project.isLocal || !tab.isOnThisMac else { return false }
        return tab != .simulator || offersSimulator(in: project)
    }

    /// The Simulator tab shows for a project with an app that runs in one,
    /// and in any chat that has shown a simulator: one its agent opened, or
    /// one the user asked for from the Inspector menu.
    private func offersSimulator(in project: Project) -> Bool {
        if inspectorState.hasShownSimulator || simulatorProjects[project.workspace?.folders ?? []] == true { return true }
        guard let chat = inspectorChat, chat.hostID == localHost?.id else { return false }
        return simulators.shown[chat.taskID] != nil
    }

    /// Looks once at what a project on this Mac holds, for its Simulator tab.
    func detectSimulatorApp(in project: Project) async {
        guard project.isLocal, let folders = project.workspace?.folders, simulatorProjects[folders] == nil else { return }
        simulatorProjects[folders] = await Task.detached(priority: .utility) {
            SimulatorProjects.runInSimulator(folders: folders)
        }.value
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

    /// Opens a tab that shows something of a chat's, such as its
    /// simulator, when that chat is on screen.
    func showInspector(_ tab: InspectorTab, for taskID: String) {
        guard let hostID = localHost?.id, inspectorChat == TaskRef(hostID: hostID, taskID: taskID) else { return }
        showInspector(tab)
    }
}
