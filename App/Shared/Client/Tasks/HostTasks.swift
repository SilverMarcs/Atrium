import Foundation
import Observation

/// The client view of a task snapshot. Lists observe the full collection.
/// A chat observes its own row and the branches of the task tree it reads.
@MainActor
@Observable
final class HostTasks {
    private(set) var tasks: [WireTask] = []
    private(set) var workspaces: [WireWorkspace] = []
    private(set) var providers: [WireProvider] = []
    private(set) var isRefreshing = false
    private(set) var snoozeDuration = SnoozeDuration.default
    private(set) var isOverloaded = false

    private let byID = KeyedState<WireTask>()
    private let childIDs = KeyedState<[String]>()
    private let sideChatIDs = KeyedState<String>()

    func update(_ snapshot: WireTasksSnapshot, delta: WireTasksDelta?) {
        workspaces = snapshot.workspaces
        providers = snapshot.providers
        isRefreshing = snapshot.isRefreshing
        snoozeDuration = snapshot.snoozeDuration
        isOverloaded = snapshot.isOverloaded

        // Most events update one existing task. Only rebuild relationships
        // when a task joins, leaves or moves, or on a full reconciliation.
        if let delta {
            guard !delta.upsertedTasks.isEmpty || !delta.removedTaskIDs.isEmpty else { return }
            let changedTree = !delta.removedTaskIDs.isEmpty || delta.upsertedTasks.contains {
                byID[$0.id]?.origin != $0.origin
            }
            for id in delta.removedTaskIDs { byID[id] = nil }
            for task in delta.upsertedTasks where byID[task.id] != task { byID[task.id] = task }
            tasks = snapshot.tasks
            if !changedTree { return }
        } else {
            byID.replace(with: Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
            tasks = snapshot.tasks
        }

        var children: [String: [String]] = [:]
        var sideChats: [String: String] = [:]
        for task in tasks {
            guard let parent = task.origin?.parentID else { continue }
            if task.isSideChat {
                if sideChats[parent] == nil { sideChats[parent] = task.id }
            } else {
                children[parent, default: []].append(task.id)
            }
        }
        childIDs.replace(with: children)
        sideChatIDs.replace(with: sideChats)
    }

    func contains(_ id: String) -> Bool { byID.hasContent(for: id) }

    func task(_ id: String) -> WireTask? { byID[id] }

    /// Only parents with children have an entry. Checking membership doesn't
    /// subscribe a view to changes in the children's rows.
    func hasChildren(of id: String) -> Bool { childIDs.hasContent(for: id) }

    func workingChildCount(of id: String) -> Int {
        (childIDs[id] ?? []).count { byID[$0]?.status.isWorking == true }
    }

    /// The subagents a task's agent ran, newest first.
    func children(of id: String) -> [WireTask] {
        (childIDs[id] ?? []).compactMap { byID[$0] }.sorted(by: WireTask.newestFirst)
    }

    func sideChat(of id: String) -> WireTask? {
        sideChatIDs[id].flatMap { byID[$0] }
    }

    func parent(of task: WireTask) -> WireTask? {
        task.origin?.parentID.flatMap { byID[$0] }
    }

    /// Every subagent below a task, at any depth.
    func descendants(of id: String) -> [WireTask] {
        var found: [WireTask] = []
        var pending = [id]
        var visited: Set<String> = [id]
        while let next = pending.popLast() {
            for child in children(of: next) where visited.insert(child.id).inserted {
                found.append(child)
                pending.append(child.id)
            }
        }
        return found
    }

    /// Whether any subagent below a task, at any depth, is waiting for an answer.
    func subagentsNeedInput(_ id: String) -> Bool {
        descendants(of: id).contains { $0.status == .waiting }
    }
}
