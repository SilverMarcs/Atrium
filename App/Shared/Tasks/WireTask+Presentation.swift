import Foundation

extension WireTask {
    var modelSelection: TaskModelSelection {
        TaskModelSelection(
            model: model,
            reasoningEffort: reasoningEffort,
            isFastMode: isFastMode == true,
            canSelectModel: actions.contains(.selectModel)
        )
    }

    var menuState: TaskMenuState {
        TaskMenuState(allowed: actions)
    }
}

extension HostTask {
    var menuState: TaskMenuState { task.menuState }
}

extension Set where Element == TaskCapability {
    nonisolated func allows(_ action: TaskMenuAction) -> Bool {
        switch action {
        case .settle: contains(.settle)
        case .restore: contains(.restore)
        case .snooze: contains(.snooze)
        case .unsnooze: contains(.unsnooze)
        case .fork: contains(.fork)
        case .rename: contains(.rename)
        case .markRead: contains(.markRead)
        case .markUnread: contains(.markUnread)
        case .delete: contains(.delete)
        }
    }
}
