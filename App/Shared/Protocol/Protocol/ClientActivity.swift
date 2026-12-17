import Foundation

/// Only visible transcripts suppress alerts and count as visits in T3,
/// since a document or another chat can cover the selected task.
nonisolated struct ClientActivity: Codable, Sendable, Equatable {
    var isActive: Bool
    var taskID: String?
    var viewing: [String]?

    // Older paired clients report only their selection.
    var visibleTasks: [String] { viewing ?? taskID.map { [$0] } ?? [] }
}
