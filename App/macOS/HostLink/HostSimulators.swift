import Observation

/// The simulators each chat on this Mac shows, as the host has them. The app
/// draws and drives the simulators themselves.
@MainActor
@Observable
final class HostSimulators: SimulatorLibrary {
    typealias Use = SimulatorsState.Use

    private var state = SimulatorsState()
    @ObservationIgnored var send: (SimulatorRequest) -> Void = { _ in }

    /// The simulators each chat shows, by UDID, in the order they joined it.
    var shown: [String: [String]] { state.shown }
    /// Simulators the chat's agent has used in its current turn.
    var agentUsing: Set<Use> { state.agentUsing }

    /// Whether an agent is recording a simulator.
    func isAgentRecording(_ udid: String) -> Bool { state.recording.contains(udid) }

    override var inUse: Set<String> { Set(shown.values.joined()) }

    /// Whether the user's input asks before it reaches the simulator, as while the agent uses it.
    func asksBeforeUserInput(_ use: Use) -> Bool { state.asksBeforeUserInput.contains(use) }

    // Each shows here at once, and the host confirms it right after.

    func show(_ udid: String, in taskID: String) {
        if state.shown[taskID]?.contains(udid) != true { state.shown[taskID, default: []].append(udid) }
        send(.show(udid: udid, taskID: taskID))
    }

    func makeCurrent(_ udid: String, in taskID: String) {
        send(.makeCurrent(udid: udid, taskID: taskID))
    }

    func close(_ udid: String, in taskID: String) {
        state.shown[taskID]?.removeAll { $0 == udid }
        if state.shown[taskID]?.isEmpty == true { state.shown[taskID] = nil }
        send(.close(udid: udid, taskID: taskID))
        releaseUnused()
    }

    func takeControl(_ use: Use) {
        state.agentUsing.remove(use)
        state.asksBeforeUserInput.remove(use)
        send(.takeControl(use))
    }

    func stopAgentRecording(_ udid: String) { send(.stopRecording(udid: udid)) }

    override func sessionTurned(_ udid: String, to turns: Int) {
        super.sessionTurned(udid, to: turns)
        send(.turned(udid: udid, quarterTurns: turns))
    }

    func apply(_ new: SimulatorsState) {
        let old = state
        if new != old { state = new }
        for udid in Set(old.quarterTurns.keys).union(new.quarterTurns.keys) where old.quarterTurns[udid] != new.quarterTurns[udid] {
            turned(udid, to: new.quarterTurns[udid] ?? 0)
        }
        if new.shown != old.shown { releaseUnused() }
    }
}
