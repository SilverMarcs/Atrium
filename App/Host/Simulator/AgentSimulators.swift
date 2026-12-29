import Foundation
import Observation

/// The simulators each chat on this Mac shows, by task ID, each in a tab of
/// its chat area: ones its agent opens with `simulator_open`, and ones the
/// user picks. A chat only points at simulators: closing the chat or taking
/// a simulator out of it never shuts the simulator down, since agents and
/// tools such as `agent-sim` hand simulators out and take them back themselves.
@MainActor
@Observable
final class AgentSimulators: SimulatorLibrary {
    typealias Use = SimulatorsState.Use

    /// The simulators each chat shows, by UDID, in the order they joined it.
    private(set) var shown: [String: [String]] = [:]
    /// Simulators the chat's agent has used in its current turn.
    private(set) var agentUsing: Set<Use> = []
    /// Simulators the user took from the chat's agent during its turn: its
    /// simulator tools refuse them until the turn ends.
    @ObservationIgnored private var userTook: Set<Use> = []
    /// Chats whose agent's turn is under way, as it is whenever it uses a simulator.
    private var working: Set<String> = []
    /// The simulator in each chat that tools naming none act on: the one last shown.
    @ObservationIgnored private var current: [String: String] = [:]
    @ObservationIgnored private var turnEnds: [String: Task<Void, Never>] = [:]

    override var straightens: Bool { true }

    override var inUse: Set<String> { Set(shown.values.joined()) }

    /// Every chat's simulators, as the apps on this Mac show them.
    var state: SimulatorsState {
        SimulatorsState(shown: shown, agentUsing: agentUsing, asksBeforeUserInput: agentUsing.filter(asksBeforeUserInput), quarterTurns: quarterTurns,
                        recording: Set(sessions.values.filter { $0.recordingChat != nil }.map(\.udid)))
    }

    // MARK: - Across a restart

    /// What each chat shows, for the next host.
    private struct Kept: Codable {
        let shown: [String: [String]], current: [String: String], turns: [String: Int]
    }

    private static let keptKey = "simulators.kept"

    init(defaults: UserDefaults = .standard) {
        super.init()
        guard let kept = defaults.data(forKey: Self.keptKey).flatMap({ try? JSONDecoder().decode(Kept.self, from: $0) }) else { return }
        defaults.removeObject(forKey: Self.keptKey)
        (shown, current) = (kept.shown, kept.current)
        for (udid, turns) in kept.turns { turned(udid, to: turns) }
    }

    func keep(forNextHost isRestarting: Bool, in defaults: UserDefaults = .standard) {
        guard isRestarting, !shown.isEmpty else { return defaults.removeObject(forKey: Self.keptKey) }
        defaults.set(try? JSONEncoder().encode(Kept(shown: shown, current: current, turns: quarterTurns)), forKey: Self.keptKey)
    }

    // MARK: - Showing

    /// The simulator a chat's agent acts on when it names none: the one
    /// shown last, by it or the user.
    func session(for taskID: String) async -> SimulatorSession? {
        guard let udid = current[taskID] else { return nil }
        // The app may have booted it, or it's one this host never listed.
        if udid.hasPrefix("android:") { await refreshDevices() }
        let session = await session(udid: udid)
        // A tab may have closed or changed while CoreSimulator was busy.
        return current[taskID] == udid ? session : nil
    }

    /// Shows a simulator in a chat, in a tab of its own, and makes it the one
    /// its agent acts on.
    func show(_ udid: String, in taskID: String) {
        if shown[taskID]?.contains(udid) != true { shown[taskID, default: []].append(udid) }
        current[taskID] = udid
    }

    /// Makes one of a chat's simulators the one its agent acts on, as the
    /// user shows its tab.
    func makeCurrent(_ udid: String, in taskID: String) {
        if shown[taskID]?.contains(udid) == true { current[taskID] = udid }
    }

    /// Takes a simulator out of a chat, leaving it running.
    func close(_ udid: String, in taskID: String) {
        stopRecordings(by: taskID, of: udid)
        guard var list = shown[taskID], let index = list.firstIndex(of: udid) else { return }
        list.remove(at: index)
        shown[taskID] = list.isEmpty ? nil : list
        if current[taskID] == udid { current[taskID] = list.last }
        agentUsing.remove(Use(taskID: taskID, udid: udid))
        releaseUnused()
        straightenUnused(udid)
    }

    /// Takes every simulator out of a chat, as it goes away.
    func close(_ taskID: String) {
        stopRecordings(by: taskID)
        working.remove(taskID)
        guard let udids = shown.removeValue(forKey: taskID) else { return }
        current[taskID] = nil
        agentUsing = agentUsing.filter { $0.taskID != taskID }
        userTook = userTook.filter { $0.taskID != taskID }
        releaseUnused()
        udids.forEach(straightenUnused)
    }

    /// Turns a simulator upright that only the user used, in the app: letting
    /// go of a session of it does.
    private func straightenUnused(_ udid: String) {
        guard quarterTurns[udid] != nil, sessions[udid] == nil, !inUse.contains(udid) else { return }
        Task {
            _ = await session(udid: udid)
            releaseUnused()
        }
    }

    var isRecording: Bool { sessions.values.contains(where: \.isRecording) }

    func stopRecordings() async {
        for session in sessions.values where session.isRecording { await session.stopRecording() }
    }

    /// The user stops an agent's recording, whose movie it still gets.
    func stopRecording(of udid: String) {
        guard let session = sessions[udid], session.isRecording else { return }
        Task { await session.stopRecording() }
    }

    /// The simulator the chat's agent is recording; it records one at a time.
    func recordingSession(by taskID: String) -> SimulatorSession? {
        sessions.values.first { $0.recordingChat == taskID }
    }

    /// Stops what the chat's agent records, of one simulator or any.
    private func stopRecordings(by taskID: String, of udid: String? = nil) {
        guard let session = recordingSession(by: taskID), udid == nil || session.udid == udid else { return }
        Task { await session.stopRecording() }
    }

    // MARK: - Agent use

    /// What the agent's simulator tools say once the user takes the simulator.
    static let userTookControlReply = "The user took control of this simulator, so leave it alone for the rest of this turn. If you still need it, say what for and end your turn."

    /// The chat's agent uses a simulator: it stays marked for the rest of its
    /// turn, and meanwhile the user's touches and keys on it ask first.
    /// Refuses one the user took from it this turn.
    func noteAgentUse(of udid: String, by taskID: String) throws {
        let use = Use(taskID: taskID, udid: udid)
        if userTook.contains(use) { throw ToolServer.Failure(Self.userTookControlReply) }
        turnEnds[taskID]?.cancel()
        working.insert(taskID)
        agentUsing.insert(use)
    }

    /// The user's input asks before it reaches the simulator: the agent is
    /// using it, and not only marked as such while its turn winds down.
    func asksBeforeUserInput(_ use: Use) -> Bool {
        agentUsing.contains(use) && working.contains(use.taskID)
    }

    /// The user takes the simulator from the chat's agent for the rest of its
    /// turn, if it's still under way.
    func takeControl(_ use: Use) {
        if working.contains(use.taskID) { userTook.insert(use) }
        agentUsing.remove(use)
    }

    /// A chat's agent started or stopped working, which ends its marks and
    /// the user's control.
    func observe(_ thread: AgentThread) {
        let taskID = thread.id
        turnEnds[taskID]?.cancel()
        guard !thread.status.isWorking else {
            working.insert(taskID)
            return
        }
        working.remove(taskID)
        userTook = userTook.filter { $0.taskID != taskID }
        guard agentUsing.contains(where: { $0.taskID == taskID }) else { return }
        turnEnds[taskID] = Task { [weak self] in
            guard (try? await Task.sleep(for: AgentBrowsers.turnEndGrace)) != nil, let self else { return }
            agentUsing = agentUsing.filter { $0.taskID != taskID }
        }
    }
}
