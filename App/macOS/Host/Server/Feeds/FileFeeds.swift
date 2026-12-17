import Foundation

/// Watch the directory on the Mac. Each client lists its contents through T3.
@MainActor
final class DirectoryFeed: TopicFeed {
    let workspaceID: UUID
    let path: String
    private let access: WorkspaceAccess
    private var watcher: FileSystemWatcher?

    init(workspaceID: UUID, path: String, access: WorkspaceAccess) {
        self.workspaceID = workspaceID
        self.path = path
        self.access = access
    }

    var current: HostEvent? {
        guard access.allows(path) else { return nil }
        return .directoryChanged(workspaceID: workspaceID, path: path)
    }

    func start(publish: @escaping (HostEvent) -> Void) {
        let folder = path
        watcher = FileSystemWatcher(url: URL(filePath: path), latency: 0.3) { @Sendable [weak self] paths in
            guard paths.contains(where: { ($0 as NSString).deletingLastPathComponent == folder || $0 == folder }) else { return }
            Task { @MainActor [weak self] in
                if let event = self?.current { publish(event) }
            }
        }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }
}

/// Tells clients when a file they show changes on the host, so they reload it.
@MainActor
final class FileFeed: TopicFeed {
    let workspaceID: UUID
    let path: String
    let current: HostEvent? = nil

    private var watcher: FileSystemWatcher?
    private var modified: Date?

    init(workspaceID: UUID, path: String) {
        self.workspaceID = workspaceID
        self.path = path
    }

    func start(publish: @escaping (HostEvent) -> Void) {
        let file = path
        modified = Self.modificationDate(of: file)
        watcher = FileSystemWatcher(url: URL(filePath: path).deletingLastPathComponent(), latency: 0.3) { @Sendable [weak self] paths in
            guard paths.contains(file) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let modified = Self.modificationDate(of: file)
                guard modified != self.modified else { return }
                self.modified = modified
                publish(.fileChanged(workspaceID: self.workspaceID, path: file))
            }
        }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
    }

    private nonisolated static func modificationDate(of path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}
