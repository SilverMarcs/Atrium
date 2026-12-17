import Foundation

nonisolated extension WireTasksSnapshot {
    /// The subagents a task's agent ran, newest first.
    func children(of id: String) -> [WireTask] {
        tasks.filter { $0.lineage?.parentThreadId == id && $0.isSubagent }.sorted(by: WireTask.newestFirst)
    }

    /// The side chat about a task's conversation, while it lasts.
    func sideChat(of id: String) -> WireTask? {
        tasks.first { $0.lineage?.parentThreadId == id && $0.isSideChat }
    }

    /// The session a subagent works for or a side chat asks about, when that session is listed.
    func parent(of task: WireTask) -> WireTask? {
        guard task.isSubagent || task.isSideChat, let id = task.lineage?.parentThreadId else { return nil }
        return tasks.first { $0.id == id }
    }
}
