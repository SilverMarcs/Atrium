import Foundation

/// Task and availability distinguish initial placement from live updates;
/// count and newest ID distinguish new messages from growth or shrinking.
nonisolated struct TranscriptTracker: Equatable {
    let taskID: String
    let hasTranscript: Bool
    let count: Int
    let lastID: String?
    /// The row of the prompt waiting for the turn to end, which becomes the
    /// newest prompt in its place once the host sends it.
    var queuedRowID: String? = nil
    /// A retained detail view can reopen a chat with the same messages.
    var visit: UUID? = nil

    func reopens(_ previous: TranscriptTracker) -> Bool {
        taskID == previous.taskID && previous.visit != nil && visit != nil && visit != previous.visit
    }
}
