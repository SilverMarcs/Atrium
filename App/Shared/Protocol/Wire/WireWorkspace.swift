import Foundation

/// Only these decorations come from the Mac. A companion subscribes to its
/// own T3 project list, including draft defaults and tracked folders.
nonisolated struct WorkspaceMetadata: Codable, Hashable, Sendable {
    let order: Int
    let mainCheckouts: [String: String]
    let directory: String
    let projectType: String
    let projectIcon: String?
    let customIconKey: String?
    let scratchpad: [ScratchpadDraft]
    let runningCommandCount: Int
}

nonisolated extension WireWorkspace {
    var path: String { folders.first ?? "" }
    var directory: String { metadata?.directory ?? path }
    var projectType: String { metadata?.projectType ?? "none" }
    var projectIcon: String? { metadata?.projectIcon }
    var customIconKey: String? { metadata?.customIconKey }
    var scratchpad: [ScratchpadDraft] { metadata?.scratchpad ?? [] }
    var runningCommandCount: Int { metadata?.runningCommandCount ?? 0 }
}

nonisolated extension WireTasksSnapshot {
    mutating func apply(_ sidebar: T3Sidebar) {
        tasks = sidebar.tasks
        snoozePresets = sidebar.snoozePresets
        olderSettled = sidebar.olderSettled
    }

    mutating func decorate(with metadata: [UUID: WorkspaceMetadata]) {
        for index in workspaces.indices {
            workspaces[index].metadata = metadata[workspaces[index].id]
        }
        // Keep Projects drag ordering. New T3 rows stay visible while their
        // host metadata is still in flight.
        workspaces.sort { ($0.metadata?.order ?? .max) < ($1.metadata?.order ?? .max) }
    }
}
