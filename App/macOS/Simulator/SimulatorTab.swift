import Observation
import SwiftUI

/// One of a chat's simulators in a tab, and how big it shows there.
@MainActor
@Observable
final class SimulatorTab {
    enum Zoom: Equatable {
        /// As big as the tab has room for.
        case fit
        /// Times the device's size in points: 1 is actual size.
        case scale(CGFloat)
    }

    /// The chat the tab belongs to, by task ID.
    let taskID: String
    /// Which simulator, by UDID; nil in a tab just opened, until one's chosen.
    var udid: String?
    var zoom = Zoom.fit
    /// Something the user asked of the simulator that failed, for an alert.
    var problem: SimulatorProblem?
    /// How big the device shows now, fitted or not, for zooming from there.
    @ObservationIgnored var shownScale: CGFloat = 1
    @ObservationIgnored private weak var simulators: HostSimulators?

    init(udid: String?, in taskID: String, of simulators: HostSimulators) {
        self.udid = udid
        self.taskID = taskID
        self.simulators = simulators
    }

    /// Zooms the device, animating to its new size.
    func zoom(_ zoom: Zoom) {
        withAnimation(.smooth(duration: 0.3)) { self.zoom = zoom }
    }

    /// How small and big the device can show.
    static let scales: ClosedRange<CGFloat> = 0.25...4

    func zoomIn() { zoom(.scale(Self.scales.clamp(shownScale * 1.25))) }
    func zoomOut() { zoom(.scale(Self.scales.clamp(shownScale / 1.25))) }

    /// Takes its simulator out of the chat, as the tab closes; it keeps running.
    func close() {
        if let udid { simulators?.close(udid, in: taskID) }
    }

    /// Makes its simulator the one the chat's agent acts on, as the tab shows.
    func makeCurrent() {
        if let udid { simulators?.makeCurrent(udid, in: taskID) }
    }

    /// Shows a simulator in the tab in place of the one it showed.
    func show(_ udid: String) {
        if let old = self.udid, old != udid { simulators?.close(old, in: taskID) }
        // Before the chat has it, so the sync finds it already in a tab.
        self.udid = udid
        simulators?.show(udid, in: taskID)
    }

    /// The simulator, once the host has it open.
    var simulator: SimulatorState? { udid.flatMap { simulators?.simulator($0) } }

    /// The simulator as last listed.
    var device: SimulatorDevice? { udid.flatMap { udid in simulators?.devices.first { $0.udid == udid } } }

    /// Whether the chat's agent has used it in its current turn.
    var isAgentUsing: Bool {
        use.map { simulators?.isAgentUsing($0) == true } ?? false
    }

    /// Whether the user's touches and keys ask first, while the agent uses it.
    var asksBeforeUserInput: Bool {
        use.map { simulators?.asksBeforeUserInput($0) == true } ?? false
    }

    /// The user takes it from the chat's agent for the rest of its turn.
    func takeControl() {
        if let use { simulators?.takeControl(use) }
    }

    /// Sends the user's touch, key or button press.
    func send(_ event: SimulatorInputEvent) {
        if let use { simulators?.send(.input(use, event)) }
    }

    /// Does something to the simulator, or shows an alert with `failure` as its title.
    func run(_ failure: String, _ action: SimulatorAction) {
        guard let udid else { return }
        Task {
            do { try await simulators?.perform(action, on: udid) } catch { problem = SimulatorProblem(failure, error) }
        }
    }

    /// The same, once the user takes it from the agent if it's using it.
    func act(_ failure: String, _ action: SimulatorAction) {
        userActs { [weak self] in self?.run(failure, action) }
    }

    /// Does what the user asked of the simulator, such as going home or
    /// turning it: straight away, or while the agent uses it, once the user
    /// takes control.
    func userActs(_ action: @escaping () -> Void) {
        guard asksBeforeUserInput else { return action() }
        (NSApp.keyWindow ?? NSApp.mainWindow)?.askToTakeControl(of: "simulator") { [weak self] in
            self?.takeControl()
            action()
        }
    }

    private var use: HostSimulators.Use? {
        udid.map { HostSimulators.Use(taskID: taskID, udid: $0) }
    }
}

extension ClosedRange where Bound == CGFloat {
    func clamp(_ value: CGFloat) -> CGFloat { Swift.min(Swift.max(value, lowerBound), upperBound) }
}
