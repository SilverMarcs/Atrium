import Foundation

/// A chat's simulators as its host has them. Each app shows and drives the
/// simulators themselves.
nonisolated struct SimulatorsState: Codable, Sendable, Equatable {
    /// A chat's agent using one of its simulators.
    struct Use: Codable, Sendable, Hashable {
        let taskID: String
        let udid: String
    }

    /// The simulators each chat shows, by UDID, in the order they joined it.
    var shown: [String: [String]] = [:]
    /// Simulators the chat's agent has used in its current turn.
    var agentUsing: Set<Use> = []
    /// Those the user's input asks before reaching.
    var asksBeforeUserInput: Set<Use> = []
    /// How far each is turned clockwise, in quarter turns, when it's turned.
    var quarterTurns: [String: Int] = [:]
    /// Those an agent is recording.
    var recording: Set<String> = []
}

nonisolated enum SimulatorRequest: Codable, Sendable {
    case show(udid: String, taskID: String)
    case makeCurrent(udid: String, taskID: String)
    case close(udid: String, taskID: String)
    case takeControl(SimulatorsState.Use)
    /// The app turned a simulator, which both keep track of.
    case turned(udid: String, quarterTurns: Int)
    /// Stops an agent's recording, which keeps its movie.
    case stopRecording(udid: String)
}
