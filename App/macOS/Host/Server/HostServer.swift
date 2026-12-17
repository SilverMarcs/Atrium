import Foundation
import Observation
import SystemConfiguration

/// Local-only services and window lifetime. Companions speak directly to T3.
@MainActor @Observable
final class HostServer {
    let t3: T3Backend
    let connect: T3Connect
    @ObservationIgnored var onEvent: ((HostEvent) -> Void)?
    @ObservationIgnored private var feeds: [HostTopic: any TopicFeed] = [:]
    let hostName = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
    let hostIcon: HostIcon = .default

    var hello: HostHello {
        HostHello(hostID: "local", hostName: hostName, hostIcon: hostIcon,
                  homeDirectory: FileManager.default.homeDirectoryForCurrentUser.filePath)
    }

    init() {
        let backend = T3Backend()
        t3 = backend
        connect = T3Connect(backend: backend)
        NotificationRouting.shared.onCameToFront = { [weak self] in
            NotificationRouting.shared.mac?.clearAlerts()
            self?.connect.notify { id, labels in PushHost.shared.clear(hostID: id, clientLabels: labels) }
        }
        backend.onAttention = { [weak self] task, body in
            if NotificationRouting.shared.shouldNotifyMac(taskID: task.id) {
                NotificationRouting.shared.mac?.alert(taskID: task.id, title: task.title,
                    projectName: task.projectName, body: body)
            }
            self?.connect.notify { id, labels in
                PushHost.shared.alert(hostID: id, clientLabels: labels, title: task.projectName,
                                      subtitle: task.title, body: body, taskID: task.id)
            }
        }
        backend.connect()
        connect.start()
    }

    func disconnect() {
        onEvent = nil
        feeds.values.forEach { $0.stop() }
        feeds.removeAll()
    }

    private func workspace(_ id: UUID) -> WireWorkspace? {
        t3.snapshot?.workspaces.first { $0.id == id }
    }

    func handle(_ request: HostRequest) async -> HostReply {
        switch request {
        case .activity(let activity):
            NotificationRouting.shared.macVisibleTasks = activity.visibleTasks
            t3.setActivity(activity)
        case .subscribe(.commands), .subscribe(.commandOutput), .unsubscribe(.commands),
             .unsubscribe(.commandOutput), .workspace, .command:
            return await t3.send(request)
        case .subscribe(let topic):
            guard let feed = feed(for: topic) else { return .missingProject }
            if let current = feed.current { onEvent?(current) }
            feed.refresh()
        case .unsubscribe(let topic):
            feeds.removeValue(forKey: topic)?.stop()
        case .addWorkspace(let paths):
            guard let paths = WorkspaceService.folders(paths), !paths.isEmpty else { return .missingProject }
            return await t3.send(HostRequest.addWorkspace(paths: paths))
        case .localFile(let workspaceID, let request):
            guard let workspace = workspace(workspaceID) else { return .missingProject }
            return await FileService.handle(request, in: workspace, t3: t3)
        }
        return .done
    }

    private func feed(for topic: HostTopic) -> (any TopicFeed)? {
        if let feed = feeds[topic] { return feed }
        let feed: any TopicFeed
        switch topic {
        case .directory(let workspaceID, let path):
            guard let workspace = workspace(workspaceID), workspace.access.allows(path) else { return nil }
            feed = DirectoryFeed(workspaceID: workspaceID, path: path, access: workspace.access)
        case .file(let workspaceID, let path):
            guard let workspace = workspace(workspaceID), workspace.access.allows(path) else { return nil }
            feed = FileFeed(workspaceID: workspaceID, path: path)
        default: return nil
        }
        feeds[topic] = feed
        feed.start { [weak self] event in self?.onEvent?(event) }
        return feed
    }
}

private extension HostReply {
    static let missingProject = HostReply.failed(message: "That project is no longer on this host.")

}
