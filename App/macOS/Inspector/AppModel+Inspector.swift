import SwiftUI

extension AppModel {
    /// Whether the chat on screen shows its inspector, kept for each chat
    /// while the app runs. Put away while its tabs are expanded.
    var showingInspector: Bool {
        get {
            guard let chat = selectedTask?.id else { return false }
            guard let stage = stages[chat] else { return true }
            return stage.showsInspector && !stage.isExpanded
        }
        set {
            guard let stage = stageOpening() else { return }
            // Expanded, the inspector is away whatever it's set to; showing
            // it brings the tabs back into it.
            if stage.isExpanded {
                if newValue { stage.setExpanded(false) }
                return
            }
            stage.showsInspector = newValue
        }
    }

    /// Carries the inspector and tabs across the new chat's first prompt.
    func transferInspector(from draft: TaskRef, to task: TaskRef) {
        InspectorWidthMemory.transfer(from: draft, to: task)
        if let stage = stages.removeValue(forKey: draft), stages[task] == nil { stages[task] = stage }
    }
}
