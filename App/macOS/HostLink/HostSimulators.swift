import Foundation
import IOSurface
import Observation

/// This Mac's simulators, and the ones each chat shows, as the host has them.
/// The host runs them: the app shows their pictures and sends the user's input.
@MainActor
@Observable
final class HostSimulators {
    typealias Use = SimulatorsState.Use

    /// Nil until the host has said.
    private var state: SimulatorsState?
    private var drawings: [String: SimulatorDrawing.Set] = [:]
    @ObservationIgnored weak var host: MacHost?
    /// The views that show a simulator's picture, by the ID it comes under.
    @ObservationIgnored private var watching: [UUID: (view: SimulatorDisplayView, udid: String)] = [:]

    /// The simulators each chat shows, by UDID, in the order they joined it.
    var shown: [String: [String]] { state?.shown ?? [:] }

    // MARK: - What there is

    /// Whether the host can be asked about simulators.
    var isReady: Bool { state?.library != nil }
    /// The host is still one up to 1.4.3, which left simulators to the app.
    var needsNewerHost: Bool { state != nil && state?.library == nil }
    /// Whether either platform is available, taken as so until the host says otherwise.
    var isAvailable: Bool { state?.library?.isAvailable ?? true }
    var hasAndroidSDK: Bool { state?.library?.hasAndroidSDK == true }
    var androidProblem: String? { state?.library?.androidProblem }
    /// Apple simulators and configured Android virtual devices.
    var devices: [SimulatorDevice] { state?.library?.devices ?? [] }

    /// A simulator the host has open, as one is that a tab shows.
    func simulator(_ udid: String) -> SimulatorState? { state?.library?.open[udid] }

    /// Has the host list the simulators again, and open the one a tab shows.
    func refresh(opening udid: String? = nil) { send(.refresh(udid: udid)) }

    /// Whether a project's folders hold an app that runs in a simulator, or nil when the host can't say.
    func hasApp(in folders: [String]) async -> Bool? {
        guard case .simulator(.hasApp(let hasApp))? = try? await host?.perform(.simulator(.hasApp(folders: folders))) else { return nil }
        return hasApp
    }

    // MARK: - In chats

    /// Whether the chat's agent has used it in its current turn.
    func isAgentUsing(_ use: Use) -> Bool { state?.agentUsing.contains(use) == true }

    /// Whether the user's input asks before it reaches the simulator, as while the agent uses it.
    func asksBeforeUserInput(_ use: Use) -> Bool { state?.asksBeforeUserInput.contains(use) == true }

    /// Whether an agent is recording a simulator.
    func isAgentRecording(_ udid: String) -> Bool { state?.recording.contains(udid) == true }

    // Each shows here at once, and the host confirms it right after.

    func show(_ udid: String, in taskID: String) {
        if shown[taskID]?.contains(udid) != true { state?.shown[taskID, default: []].append(udid) }
        send(.show(udid: udid, taskID: taskID))
    }

    func makeCurrent(_ udid: String, in taskID: String) {
        send(.makeCurrent(udid: udid, taskID: taskID))
    }

    func close(_ udid: String, in taskID: String) {
        state?.shown[taskID]?.removeAll { $0 == udid }
        if shown[taskID]?.isEmpty == true { state?.shown[taskID] = nil }
        send(.close(udid: udid, taskID: taskID))
    }

    func takeControl(_ use: Use) {
        state?.agentUsing.remove(use)
        state?.asksBeforeUserInput.remove(use)
        send(.takeControl(use))
    }

    // MARK: - Using one

    func send(_ request: SimulatorRequest) { host?.send(.simulator(request)) }

    func perform(_ action: SimulatorAction, on udid: String) async throws {
        try await host?.perform(.simulator(.act(udid: udid, action)))
    }

    /// `light` or `dark`, when it could be read.
    func appearance(of udid: String) async -> String? {
        guard case .simulator(.appearance(let appearance))? = try? await host?.perform(.simulator(.appearance(udid: udid))) else { return nil }
        return appearance
    }

    // MARK: - Drawings

    /// The device around the screen that shows, once `loadDrawing` has got it.
    func drawing(of simulator: SimulatorState) -> SimulatorDrawing? {
        drawings[simulator.device.udid]?.drawing(inner: simulator.showsInnerScreen, screen: simulator.pointSize)
    }

    func loadDrawing(of udid: String) async {
        guard drawings[udid] == nil else { return }
        do {
            guard case .simulator(.chrome(let chrome, let inner))? = try await host?.perform(.simulator(.chrome(udid: udid))) else { return }
            drawings[udid] = SimulatorDrawing.Set(chrome, inner: inner)
        } catch HostClientError.rejected {
            drawings[udid] = SimulatorDrawing.Set(nil, inner: nil)
        } catch {}
    }

    // MARK: - Pictures

    /// Shows every picture of a simulator in a view, until `stopWatching`.
    func watch(_ udid: String, in view: SimulatorDisplayView) -> UUID {
        let id = UUID()
        watching[id] = (view, udid)
        send(.watch(udid: udid, view: id))
        return id
    }

    func stopWatching(_ id: UUID) {
        guard watching.removeValue(forKey: id) != nil else { return }
        send(.unwatch(view: id))
    }

    /// The view a picture is for, unless it stopped showing the simulator.
    func view(_ id: UUID) -> SimulatorDisplayView? { watching[id]?.view }

    // MARK: - Connection

    /// A host that just started, or lost the app for a moment, doesn't know what's on screen.
    func hostConnected() {
        for (id, watch) in watching { send(.watch(udid: watch.udid, view: id)) }
    }

    func apply(_ new: SimulatorsState) {
        if new != state { state = new }
    }
}
