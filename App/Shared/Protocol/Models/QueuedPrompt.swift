import Foundation

/// A prompt waiting on its host for the agent’s turn to end.
nonisolated extension QueuedPrompt {
    static func joined(_ text: String, to waiting: String) -> String {
        [waiting, text].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
