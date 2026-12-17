import Foundation

/// An outgoing message until T3 publishes the same ID in its transcript or queue.
nonisolated struct PendingPrompt: Identifiable, Equatable, Sendable, Codable {
    private(set) var id = UUID()
    let text: String
    let images: [Data]
    let prefersQueue: Bool

    var timelineID: String { id.uuidString }
}
