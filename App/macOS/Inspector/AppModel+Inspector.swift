import SwiftUI

/// Whether a chat shows its inspector and which tab, kept while the app
/// runs: each chat opens as it was left, and every chat starts afresh at launch.
struct ChatInspectorState: Equatable {
    var isPresented = true
    var tab: InspectorTab = .files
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
        inspectorState = state
    }

    /// The tab the inspector shows.
    var inspectorTab: InspectorTab { inspectorState.tab }
}
