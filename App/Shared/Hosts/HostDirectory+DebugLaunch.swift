#if DEBUG
import Foundation

extension HostDirectory {
    /// Lets development builds pair and open a task at launch, for testing
    /// without a camera or clicks. `DIFFS_DEBUG_PAIR` holds pairing links
    /// separated by spaces; `DIFFS_DEBUG_OPEN` names a task as `hostID/taskID`,
    /// `hostID/first` for the host's newest task, or `hostID/draft` for a new
    /// task in the host's first project. `DIFFS_DEBUG_DEMO` starts the demo.
    func applyDebugLaunch() async {
        let environment = ProcessInfo.processInfo.environment
        for link in (environment["DIFFS_DEBUG_PAIR"] ?? "").split(separator: " ").compactMap({ URL(string: String($0)).flatMap(PairingLink.init(url:)) }) {
            _ = try? await connections.pair(with: link)
        }
        if environment["DIFFS_DEBUG_DEMO"] != nil { startDemo() }
        guard let target = environment["DIFFS_DEBUG_OPEN"]?.split(separator: "/", maxSplits: 1), target.count == 2,
              let host = host(String(target[0])) else { return }
        if target[1] == "draft" {
            while !host.canStartTask { try? await Task.sleep(for: .milliseconds(100)) }
            if let workspace = host.tasks?.workspaces.first { openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: workspace.id)) }
            return
        }
        // A host lists its tasks once its agents have loaded them.
        while host.tasks?.tasks.isEmpty != false { try? await Task.sleep(for: .milliseconds(100)) }
        let taskID = target[1] == "first" ? host.tasks?.tasks.first?.id : String(target[1])
        if let taskID { pendingTask = TaskRef(hostID: host.id, taskID: taskID) }
    }
}
#endif
