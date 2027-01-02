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

        testNewProviders()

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
        func pressure(idle: UInt32, loadPerCore: Double) -> AgentLoad.CPU.Pressure {
            AgentLoad.CPU(idle: idle, total: 100, loadPerCore: loadPerCore).pressure(since: previous)
        }
        func sample(idle: UInt32, loadPerCore: Double = 3) {
            load.updateWarning(pressure(idle: idle, loadPerCore: loadPerCore))
        }

        // Lower priority at 1.5, keep it low while busy, and restore at 20% idle.
        precondition(!pressure(idle: 5, loadPerCore: 1.49).isSaturated)
        precondition(pressure(idle: 5, loadPerCore: 1.5).isSaturated)
        precondition(pressure(idle: 9, loadPerCore: 3).isSaturated)
        precondition(pressure(idle: 10, loadPerCore: 3) == .busy)
        precondition(pressure(idle: 19, loadPerCore: 3) == .busy)
        precondition(pressure(idle: 20, loadPerCore: 3) == .normal)

        // Sustained elevated pressure alone should never warn.
        for _ in 0..<10 { sample(idle: 5, loadPerCore: 2.99) }
        precondition(!load.isOverloaded)

        // Even back-to-back 27-second bursts separated by one busy
        // sample should leave the warning off.
        for _ in 0..<2 {
            for _ in 0..<9 {
                sample(idle: 5)
                precondition(!load.isOverloaded)
            }
            sample(idle: 10)
            precondition(!load.isOverloaded)
        }
        // A lingering load average is not enough on its own.
        for _ in 0..<10 { sample(idle: 50) }
        precondition(!load.isOverloaded)

        for _ in 0..<9 { sample(idle: 9) }
        precondition(!load.isOverloaded)
        sample(idle: 9)
        precondition(load.isOverloaded)

        // Clear after two elevated readings, even while priority stays low.
        sample(idle: 30)
        precondition(load.isOverloaded)
        sample(idle: 5)
        sample(idle: 5, loadPerCore: 2.99)
        precondition(load.isOverloaded)
        sample(idle: 5, loadPerCore: 2.99)
        precondition(!load.isOverloaded)

        for _ in 0..<10 { sample(idle: 5) }
        precondition(load.isOverloaded)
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

    /// A host describes its providers, so this build shows one it has never heard of.
    private static func testNewProviders() {
        func roundTrip<Value: Codable>(_ value: Value) -> Value {
            try! JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
        }
        func decode<Value: Decodable>(_ type: Value.Type, _ json: String) -> Value {
            try! JSONDecoder().decode(type, from: Data(json.utf8))
        }
        let nova = AgentProvider(rawValue: "nova")
        // IDs stay the plain strings every released build reads and writes.
        precondition(String(decoding: try! JSONEncoder().encode([AgentProvider.codex, nova]), as: UTF8.self) == #"["codex","nova"]"#)

        let info = AgentProviderInfo(id: nova, name: "Nova Code", tint: .init(red: 1, green: 0, blue: 0.5), icon: Data([1, 2]),
                                     installationGuide: URL(string: "https://example.com"), confirmsPermissionMode: true)
        let task = WireTask(id: "nova:1", title: "", provider: nova, status: .idle, projectName: "", path: "/", directory: "/",
                            updatedAt: .distantPast, hasUnreadResult: false, isSettled: false, supportsDeletion: false, actions: [.prompt])
        let before = WireTasksSnapshot(tasks: [], workspaces: [], providers: [WireProvider(info: .known(.codex), isAvailable: true, deletionMessage: "")])
        var after = before
        after.tasks = [task]
        after.providers.append(WireProvider(info: info, isAvailable: true, deletionMessage: "Gone"))
        precondition(roundTrip(after) == after)
        // And as a change to a host already shown, such as when its CLI gets installed.
        var applied = before
        applied.apply(roundTrip(WireTasksDelta(from: before, to: after)))
        precondition(applied == after && applied.providers[1].info == info)

        // Hosts from before descriptions only send IDs.
        let old = decode([WireProvider].self, #"[{"provider":"grok","isAvailable":true},{"provider":"nova-code","isAvailable":true}]"#)
        precondition(old.map(\.info.name) == ["Grok Build", "Nova Code"])
        precondition(AgentProviderInfo.known(.claude).confirmsPermissionMode && !AgentProviderInfo.known(nova).confirmsPermissionMode)
        // A detail this build can't read costs only itself.
        let odd = decode(WireProvider.self, #"{"provider":"nova","info":{"id":"nova","name":"Nova","tint":"red","icon":7},"isAvailable":true}"#)
        precondition(odd.info.name == "Nova" && odd.info.tint == nil && odd.info.icon == nil)

        // What the host has: IDs are unique, and can start a task ID.
        let ids = AgentProviderDefinition.all.map(\.info.id.rawValue)
        precondition(Array(ids.prefix(4)) == ["codex", "claude", "antigravity", "grok"])
        precondition(Set(ids).count == ids.count && ids.allSatisfy { !$0.isEmpty && !$0.contains(":") })
        precondition(nova.definition == nil && nova.name == "Nova")
    }
}
