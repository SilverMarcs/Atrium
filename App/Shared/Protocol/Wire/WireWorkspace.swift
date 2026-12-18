import Foundation

nonisolated extension WireWorkspace {
    var path: String { folders.first ?? "" }
    var directory: String { path }
}

nonisolated extension WireTasksSnapshot {
    mutating func apply(_ sidebar: T3Sidebar) {
        tasks = sidebar.tasks
        snoozePresets = sidebar.snoozePresets
        olderSettled = sidebar.olderSettled
        hostName = sidebar.hostName
    }
}
