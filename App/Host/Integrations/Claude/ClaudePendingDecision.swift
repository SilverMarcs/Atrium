import Foundation

@MainActor
struct ClaudePendingDecision {
    let sessionID: String
    /// The subagent that asked, if not the main conversation.
    let agentID: String?
    let eventName: String
    let input: Data
    let continuation: CheckedContinuation<Data, Error>
}
