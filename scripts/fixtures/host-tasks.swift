import Foundation
import Observation
import Synchronization

@main
enum HostTasksTests {
    @MainActor
    static func main() {
        let store = HostTasks()
        func row(_ id: String, _ origin: WireTaskOrigin? = nil) -> WireTask {
            WireTask(id: id, title: id, provider: .codex, status: .processing, projectName: "Test",
                     path: "/", directory: "/", updatedAt: .distantPast, hasUnreadResult: false,
                     isSettled: false, supportsDeletion: true, actions: [], origin: origin)
        }
        var snapshot = WireTasksSnapshot(tasks: [row("chat"), row("child", .subagent("chat")), row("other")],
                                         workspaces: [], providers: [])
        store.update(snapshot, delta: nil)
        func change(_ edit: (inout WireTasksSnapshot) -> Void) {
            var next = snapshot
            edit(&next)
            let delta = WireTasksDelta(from: snapshot, to: next)
            snapshot.apply(delta)
            precondition(snapshot == next, "delta round trip differs")
            store.update(snapshot, delta: delta)
            precondition(store.tasks == snapshot.tasks)
            for task in snapshot.tasks { precondition(store.task(task.id) == task) }
        }
        // A mid-turn choice is visible without changing the current turn's permissions.
        let claude = AgentModel(id: "opus", resolvedID: "opus", name: "Opus", summary: "",
                                reasoningEfforts: [], supportsFastMode: false, permissionModes: PermissionMode.allCases)
        change {
            $0.tasks[0].provider = .claude
            $0.tasks[0].permissionMode = .supervised
            $0.tasks[0].pendingPermissionMode = .fullAccess
        }
        let ceiling = PermissionMode.supervised
        precondition(ceiling.allows(.supervised, pending: nil))
        precondition(!ceiling.allows(.supervised, pending: .fullAccess))
        precondition(!ceiling.allows(.fullAccess, pending: .supervised))
        precondition(PermissionMode.fullAccess.allows(.supervised, pending: .fullAccess))
        let encoded = try! JSONEncoder().encode(snapshot.tasks[0])
        let restored = try! JSONDecoder().decode(WireTask.self, from: encoded)
        let selection = restored.permissionSelection(using: [claude])
        precondition(selection?.mode == .supervised && selection?.pendingMode == .fullAccess)
        change {
            $0.tasks[0].permissionMode = .fullAccess
            $0.tasks[0].pendingPermissionMode = nil
        }
        let applied = store.task("chat")?.permissionSelection(using: [claude])
        precondition(applied?.mode == .fullAccess && applied?.pendingMode == nil)

        let presence = observe { _ = store.contains("chat") }
        let chat = observe { _ = store.task("chat") }
        let tree = observe { _ = store.descendants(of: "chat") }
        let side = observe { _ = store.sideChat(of: "chat") }
        let projects = observe { _ = store.workspaces; _ = store.providers }
        let list = observe { _ = store.tasks }
        change { $0.isRefreshing = true }
        precondition(store.isRefreshing && !list())
        change { $0.isOverloaded = true }
        precondition(store.isOverloaded && !list())
        change { $0.isOverloaded = false }
        precondition(!store.isOverloaded)
        change { $0.tasks[2].updatedAt = .now }
        store.update(snapshot, delta: nil)
        precondition(list() && !presence() && !chat() && !tree() && !side() && !projects())
        change { $0.tasks[0].updatedAt = .now }
        precondition(chat() && !presence() && !tree())
        let membership = observe { _ = store.hasChildren(of: "chat") }
        let firstChild = observe { _ = store.hasChildren(of: "child") }
        change { $0.tasks[1].updatedAt = .now }
        precondition(tree() && !membership() && store.workingChildCount(of: "chat") == 1)
        let working = observe { _ = store.workingChildCount(of: "chat") }
        change { $0.tasks[1].status = .done }
        precondition(working() && store.workingChildCount(of: "chat") == 0 && !membership())
        let descendants = observe { _ = store.descendants(of: "chat") }
        change { $0.tasks.append(row("nested", .session("child"))) }
        precondition(firstChild() && store.hasChildren(of: "child") && !membership())
        precondition(descendants() && store.descendants(of: "chat").map(\.id) == ["child", "nested"])
        change { $0.tasks[3].status = .waiting }
        precondition(store.subagentsNeedInput("chat") && !side())
        change { $0.tasks[1].origin = .sideChat("chat") }
        precondition(membership() && !store.hasChildren(of: "chat"))
        precondition(side() && store.sideChat(of: "chat")?.id == "child" && store.children(of: "chat").isEmpty)
        change { $0.tasks[1].origin = .subagent("nested") }
        precondition(store.sideChat(of: "chat") == nil && store.descendants(of: "child").count == 1)
        // Full reconciliation after an optimistic deletion and its rollback.
        var deleted = snapshot
        deleted.tasks.removeFirst()
        store.update(deleted, delta: nil)
        precondition(presence() && !store.contains("chat"))
        let missing = observe { _ = store.task("chat") }
        store.update(snapshot, delta: nil)
        precondition(missing() && store.contains("chat") && !projects())
        change { $0.tasks.removeAll() }
        precondition(store.task("chat") == nil && store.children(of: "child").isEmpty)

        let messages = KeyedState<[String]> { !$0.isEmpty }
        let first = observe { _ = messages.hasContent(for: "chat") }
        messages["chat"] = []
        precondition(!first())
        messages["chat", default: []].append("First")
        precondition(first())
        let cleared = observe { _ = messages.hasContent(for: "chat") }
        messages["chat"] = ["First", "Streaming"]
        precondition(!cleared())
        messages.removeAll()
        precondition(cleared() && !messages.hasContent(for: "chat"))
        print("Host task observation tests passed")
        testLoadWarning()
        testNewChatDefaults()
    }

    @MainActor
    private static func testLoadWarning() {
        let load = AgentLoad()
        let previous = AgentLoad.CPU(idle: 0, total: 0, loadPerCore: 0)
        func sample(idle: UInt32, loadPerCore: Double = 2) {
            let cpu = AgentLoad.CPU(idle: idle, total: 100, loadPerCore: loadPerCore)
            load.updateWarning(cpu.pressure(since: previous))
        }

        // Short spikes and a lingering load average should not add up.
        for _ in 0..<2 {
            for _ in 0..<4 { sample(idle: 5) }
            precondition(!load.isOverloaded)
            sample(idle: 10)
            precondition(!load.isOverloaded)
        }
        for _ in 0..<5 { sample(idle: 5, loadPerCore: 1.4) }
        precondition(!load.isOverloaded)
        for _ in 0..<5 { sample(idle: 50) }
        precondition(!load.isOverloaded)

        for _ in 0..<4 { sample(idle: 9, loadPerCore: 1.5) }
        precondition(!load.isOverloaded)
        sample(idle: 9, loadPerCore: 1.5)
        precondition(load.isOverloaded)
        sample(idle: 30)
        sample(idle: 15)
        sample(idle: 20)
        precondition(load.isOverloaded)
        sample(idle: 20)
        precondition(!load.isOverloaded)
        print("Host load warning tests passed")
    }

    @MainActor
    private static func observe(_ read: () -> Void) -> () -> Bool {
        let changed = Mutex(false)
        withObservationTracking(read) { changed.withLock { $0 = true } }
        return { changed.withLock { $0 } }
    }
}
