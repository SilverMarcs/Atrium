import Foundation

/// One local UI client per Mac. T3 actions go straight to the shared WebKit client.
/// Native services use the same in-process interface as paired devices.
@MainActor
final class LoopbackConnection: HostConnection {
    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onT3: ((T3Event) -> Void)?
    var onClose: ((String?) -> Void)?

    private let server: HostServer
    private var connection: ServerConnection?
    private var watched: [GitScope: [URL: FileSystemWatcher]] = [:]

    init(server: HostServer) {
        self.server = server
    }

    func start() {
        connection = server.connectLocally { [weak self] event in self?.onEvent?(event) }
        server.t3.onEvent = { [weak self] event in
            guard let self else { return }
            if case .git(let scope, let repositories) = event {
                watch(scope, roots: Set(repositories.map(\.repositoryRootURL)))
            }
            onT3?(event)
        }
        if let snapshot = server.t3.snapshot { onT3?(.tasks(snapshot)) }
        onReady?()
    }

    func execute(_ action: T3Action, key: UUID?) async throws -> HostReply {
        guard connection != nil else { throw HostClientError.notConnected }
        switch action {
        case .followGit(let id, let worktrees, _):
            let scope = GitScope(workspaceID: id, worktrees: worktrees)
            if watched[scope] == nil { watched[scope] = [:] }
        case .unfollowGit(let id, let worktrees):
            let scope = GitScope(workspaceID: id, worktrees: worktrees)
            watched.removeValue(forKey: scope)?.values.forEach { $0.stop() }
        default: break
        }
        return await server.t3.send(action, key: key)
    }

    func request(_ request: HostRequest) async throws -> HostReply {
        guard let connection else { throw HostClientError.notConnected }
        return await server.handle(request, from: connection)
    }

    func close() {
        if let connection { server.disconnect(connection) }
        connection = nil
        server.t3.onEvent = nil
        for watchers in watched.values { watchers.values.forEach { $0.stop() } }
        watched.removeAll()
    }

    /// FSEvents catches external edits between T3 status events.
    private func watch(_ scope: GitScope, roots: Set<URL>) {
        guard var watchers = watched[scope], roots != Set(watchers.keys) else { return }
        for url in watchers.keys where !roots.contains(url) { watchers.removeValue(forKey: url)?.stop() }
        for url in roots where watchers[url] == nil {
            watchers[url] = FileSystemWatcher(url: url,
                ignoredSubstrings: FileSystemWatcher.defaultIgnoredSubstrings + ["/.git/"]) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, watched[scope]?[url] != nil else { return }
                    _ = await server.t3.send(T3Action.git(workspaceID: scope.workspaceID, repository: url,
                                                          operation: .refreshStatus(localOnly: true)))
                }
            }
        }
        watched[scope] = watchers
    }
}
