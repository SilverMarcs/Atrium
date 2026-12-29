import Foundation
import Observation

/// The simulators on this Mac, the sessions open on them, and the ones each
/// chat shows, by task ID, each in a tab of its chat area: ones its agent
/// opens with `simulator_open`, and ones the user picks. A chat only points at
/// simulators: closing the chat or taking a simulator out of it never shuts the
/// simulator down, since agents and tools such as `agent-sim` hand simulators
/// out and take them back themselves.
@MainActor
@Observable
final class AgentSimulators {
    typealias Use = SimulatorsState.Use

    /// Apple simulators and configured Android virtual devices.
    private(set) var devices: [SimulatorDevice] = []
    /// Whether either platform is available.
    private(set) var isAvailable = true
    private var hasAndroidSDK = false
    private(set) var androidProblem: String?
    /// ADB's connections to the virtual devices running, by UDID.
    @ObservationIgnored private var connections: [String: AndroidConnection] = [:]
    @ObservationIgnored private var listing: Task<Void, Never>?
    private(set) var sessions: [String: SimulatorSession] = [:]
    /// How far simulators with no session yet are turned, which the device doesn't say.
    private var turnsBeforeSession: [String: Int] = [:]
    private var quarterTurns: [String: Int] {
        sessions.mapValues(\.quarterTurns).filter { $0.value != 0 }.merging(turnsBeforeSession) { open, _ in open }
    }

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

    /// The app's views showing a simulator, by the view's ID.
    @ObservationIgnored var watches: [UUID: Watch] = [:]
    /// What each app holds down, by the app's connection and the simulator.
    @ObservationIgnored var held: [UUID: [String: HeldInput]] = [:]

    /// Every chat's simulators, as the apps on this Mac show them.
    var state: SimulatorsState {
        SimulatorsState(shown: shown, agentUsing: agentUsing, asksBeforeUserInput: agentUsing.filter(asksBeforeUserInput), quarterTurns: quarterTurns,
                        recording: Set(sessions.values.filter { $0.recordingChat != nil }.map(\.udid)),
                        library: .init(devices: devices, isAvailable: isAvailable, hasAndroidSDK: hasAndroidSDK,
                                       androidProblem: androidProblem, open: sessions.mapValues(\.state)))
    }

    // MARK: - Across a restart

    /// What each chat shows, for the next host.
    private struct Kept: Codable {
        let shown: [String: [String]], current: [String: String], turns: [String: Int]
    }

    private static let keptKey = "simulators.kept"

    init(defaults: UserDefaults = .standard) {
        guard let kept = defaults.data(forKey: Self.keptKey).flatMap({ try? JSONDecoder().decode(Kept.self, from: $0) }) else { return }
        defaults.removeObject(forKey: Self.keptKey)
        (shown, current) = (kept.shown, kept.current)
        for (udid, turns) in kept.turns { turned(udid, to: turns) }
    }

    func keep(forNextHost isRestarting: Bool, in defaults: UserDefaults = .standard) {
        guard isRestarting, !shown.isEmpty else { return defaults.removeObject(forKey: Self.keptKey) }
        defaults.set(try? JSONEncoder().encode(Kept(shown: shown, current: current, turns: quarterTurns)), forKey: Self.keptKey)
    }

    // MARK: - Listing

    /// Lists both platforms again, off the main thread: CoreSimulator can
    /// hold its lock for seconds while one shuts down.
    func refreshDevices() async {
        if let listing { return await listing.value }
        let task = Task {
            async let apple = SimulatorKit.devices()
            let sdk = AndroidSDK.installed
            var android: [SimulatorDevice] = []
            do {
                let listed = try await sdk?.devices() ?? []
                android = listed.map(\.device)
                connections = Dictionary(uniqueKeysWithValues: listed.compactMap { device, connection in connection.map { (device.udid, $0) } })
                androidProblem = nil
                for device in android { sessions[device.udid]?.updateAndroid(connections[device.udid]) }
            } catch {
                android = devices.filter(\.isAndroid)
                androidProblem = error.localizedDescription
            }
            let (available, simulators) = await apple
            hasAndroidSDK = sdk != nil
            isAvailable = available || hasAndroidSDK
            let found = simulators + android
            if found != devices { devices = found }
            listing = nil
        }
        listing = task
        await task.value
    }

    /// The running emulator ADB knows by a serial, such as `emulator-5554`.
    func udid(ofADB serial: String) -> String? { connections.first { $0.value.serial == serial }?.key }

    // MARK: - Sessions

    /// The session for a simulator, starting one when none is open.
    func session(udid: String) async -> SimulatorSession? {
        if let session = sessions[udid] { return session }
        let session: SimulatorSession
        if udid.hasPrefix("android:") {
            guard let device = devices.first(where: { $0.udid == udid }) else { return nil }
            session = SimulatorSession(android: device, connection: connections[udid])
        } else {
            let apple = await SimulatorKit.lookup(udid: udid)
            // A tab and an agent can both open the same device during lookup.
            if let existing = sessions[udid] { return existing }
            guard let apple, !Task.isCancelled else { return nil }
            session = SimulatorSession(apple: apple)
        }
        releaseUnused()
        session.adopt(quarterTurns: turnsBeforeSession.removeValue(forKey: udid) ?? 0)
        sessions[udid] = session
        feedWatches(of: session)
        return session
    }

    /// Sessions no chat shows, no agent has used for a while and nothing
    /// records go, checked whenever a session starts or a chat lets one go.
    private func releaseUnused() {
        let used = Set(shown.values.joined())
        let recent = Date.now.addingTimeInterval(-10 * 60)
        for (udid, session) in sessions where !used.contains(udid) && session.lastAgentUse < recent && !session.isRecording {
            sessions[udid] = nil
        }
    }

    /// Someone else turned a simulator: an app up to 1.4.3, or the host before this one.
    func turned(_ udid: String, to turns: Int) {
        if let session = sessions[udid] { return session.adopt(quarterTurns: turns) }
        turnsBeforeSession[udid] = turns == 0 ? nil : turns
    }

    // MARK: - Showing

    /// The simulator a chat's agent acts on when it names none: the one
    /// shown last, by it or the user.
    func session(for taskID: String) async -> SimulatorSession? {
        guard let udid = current[taskID] else { return nil }
        // Someone may have booted it, or it's one this host never listed.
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
        letGo(of: udid)
    }

    /// Takes every simulator out of a chat, as it goes away.
    func close(_ taskID: String) {
        stopRecordings(by: taskID)
        working.remove(taskID)
        guard let udids = shown.removeValue(forKey: taskID) else { return }
        current[taskID] = nil
        agentUsing = agentUsing.filter { $0.taskID != taskID }
        userTook = userTook.filter { $0.taskID != taskID }
        udids.forEach(letGo)
    }

    /// Lets go of a simulator once the last chat showing it is done with it.
    private func letGo(of udid: String) {
        guard !shown.values.joined().contains(udid) else { return }
        // Such as the ⌘ of the ⌘W that closed its tab.
        for client in Array(held.keys) { releaseInput(from: client, in: udid) }
        Task {
            // The user's recording has nothing left to stop it.
            if let session = sessions[udid], session.isRecording, session.recordingChat == nil { await session.stopRecording() }
            // One turned by an app up to 1.4.3 has no session yet, and turns upright as its session goes.
            if turnsBeforeSession[udid] != nil { _ = await session(udid: udid) }
            releaseUnused()
        }
    }

    var isRecording: Bool { sessions.values.contains(where: \.isRecording) }

    func stopRecordings() async {
        for session in sessions.values where session.isRecording { await session.stopRecording() }
    }

    /// The user stops a recording, an agent's too, whose movie it still gets.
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
