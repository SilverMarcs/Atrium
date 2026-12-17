import Foundation
import Observation

/// Native decorations only. Each device already has its own T3 project list.
@MainActor
final class WorkspaceMetadataFeed: TopicFeed {
    private let store: WorkspaceStore
    private var observation: Task<Void, Never>?
    private(set) var current: HostEvent?

    init(store: WorkspaceStore) {
        self.store = store
    }

    func start(publish: @escaping (HostEvent) -> Void) {
        current = .workspaceMetadata(store.metadata)
        observation = Task { [weak self, store] in
            for await metadata in Observations({ store.metadata }) {
                guard let self, !Task.isCancelled else { return }
                if case .workspaceMetadata(let previous) = current, previous == metadata { continue }
                let event = HostEvent.workspaceMetadata(metadata)
                current = event
                publish(event)
            }
        }
    }

    func stop() {
        observation?.cancel()
        observation = nil
    }
}

private extension WorkspaceStore {
    var metadata: [UUID: WorkspaceMetadata] {
        Dictionary(uniqueKeysWithValues: workspaces.enumerated().map { index, workspace in
            (workspace.id, workspace.metadata(at: index))
        })
    }
}
