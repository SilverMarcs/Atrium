import Foundation

/// A project on one host.
nonisolated struct WorkspaceRef: Hashable, Codable, Sendable {
    var hostID: String
    var workspaceID: UUID
}
