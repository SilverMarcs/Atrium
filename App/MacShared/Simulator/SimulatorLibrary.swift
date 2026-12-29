import Foundation
import Observation

/// The simulators on this Mac, and the sessions open on them. The host has
/// one for its agents, and the app another to show and drive them itself:
/// CoreSimulator and Android's emulators serve any number at once.
@MainActor
@Observable
class SimulatorLibrary {
    /// Apple simulators and configured Android virtual devices.
    private(set) var devices: [SimulatorDevice] = []
    /// Whether either platform is available.
    private(set) var isAvailable = true
    private(set) var androidProblem: String?
    private(set) var sessions: [String: SimulatorSession] = [:]
    /// How far each simulator is turned, which the app and the host tell each other.
    private(set) var quarterTurns: [String: Int] = [:]
    @ObservationIgnored private var listing: Task<Void, Never>?

    /// Whether a simulator turns upright again once its session goes: only
    /// the host does that, since the app's can go while an agent still uses it.
    var straightens: Bool { false }

    /// Simulators some chat shows, whose sessions stay open.
    var inUse: Set<String> { [] }

    /// The session for a simulator, starting one when none is open.
    func session(udid: String) async -> SimulatorSession? {
        if let session = sessions[udid] { return session }
        let session: SimulatorSession
        if udid.hasPrefix("android:") {
            guard let device = devices.first(where: { $0.udid == udid }) else { return nil }
            session = SimulatorSession(android: device)
        } else {
            let apple = await SimulatorKit.lookup(udid: udid)
            // A tab and an agent can both open the same device during lookup.
            if let existing = sessions[udid] { return existing }
            guard let apple, !Task.isCancelled else { return nil }
            session = SimulatorSession(apple: apple)
        }
        releaseUnused()
        session.adopt(quarterTurns: quarterTurns[udid] ?? 0)
        session.straightens = straightens
        session.onTurn = { [weak self] in self?.sessionTurned(udid, to: $0) }
        sessions[udid] = session
        return session
    }

    /// Sessions no chat shows, no agent has used for a while and nothing
    /// records go, checked whenever a session starts or a chat lets one go.
    func releaseUnused() {
        let used = inUse
        let recent = Date.now.addingTimeInterval(-10 * 60)
        for (udid, session) in sessions where !used.contains(udid) && session.lastAgentUse < recent && !session.isRecording {
            sessions[udid] = nil
        }
    }

    // MARK: - Turning

    /// Diffs turned a simulator here, or let go of one it had turned.
    func sessionTurned(_ udid: String, to turns: Int) {
        quarterTurns[udid] = turns == 0 ? nil : turns
    }

    /// The other side turned a simulator, which is turned already.
    func turned(_ udid: String, to turns: Int) {
        quarterTurns[udid] = turns == 0 ? nil : turns
        sessions[udid]?.adopt(quarterTurns: turns)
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
                android = try await sdk?.devices() ?? []
                androidProblem = nil
                for device in android { sessions[device.udid]?.updateAndroid(device) }
            } catch {
                android = devices.filter(\.isAndroid)
                androidProblem = error.localizedDescription
            }
            let (available, simulators) = await apple
            isAvailable = available || sdk != nil
            let found = simulators + android
            if found != devices { devices = found }
            listing = nil
        }
        listing = task
        await task.value
    }
}
