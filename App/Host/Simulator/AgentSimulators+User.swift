import AppKit
import IOSurface

/// What the user does with simulators in the app, which shows their pictures.
extension AgentSimulators {
    // MARK: - Pictures

    /// A view of an app that shows a simulator's picture.
    struct Watch {
        let udid: String
        let client: UUID
        let send: SimulatorFeed.Send
        var feed: SimulatorFeed?
    }

    /// Sends a view every picture of a simulator until `unwatch`, from when it's open.
    func watch(_ udid: String, in view: UUID, for client: UUID, send: @escaping SimulatorFeed.Send) {
        watches[view] = Watch(udid: udid, client: client, send: send)
        if let session = sessions[udid] { feedWatches(of: session) }
    }

    func unwatch(_ view: UUID) { watches[view] = nil }

    func feedWatches(of session: SimulatorSession) {
        for (view, watch) in watches where watch.udid == session.udid {
            watches[view]?.feed = SimulatorFeed(of: session.screen, send: watch.send)
            // Keys and touches then work from the first one.
            session.appleInput?.prepare()
        }
    }

    /// An app disconnected: whatever it held down comes up again.
    func appLeft(_ client: UUID) {
        watches = watches.filter { $0.value.client != client }
        for udid in Array((held[client] ?? [:]).keys) { releaseInput(from: client, in: udid) }
        held[client] = nil
    }

    func releaseInput(from client: UUID, in udid: String) {
        guard let input = held[client]?.removeValue(forKey: udid) else { return }
        for event in input.releases { sessions[udid]?.take(event) }
    }

    // MARK: - Input

    /// The app asks before it sends any while an agent uses the simulator,
    /// but the agent can start meanwhile: then only what was held is let go.
    func take(_ event: SimulatorInputEvent, for use: Use, from client: UUID) {
        guard let session = sessions[use.udid] else { return }
        let holds = held[client]?[use.udid] ?? HeldInput()
        guard holds.isReleased(by: event) || !asksBeforeUserInput(use) else { return }
        held[client, default: [:]][use.udid] = holds.after(event)
        session.take(event)
    }

    // MARK: - Actions

    func perform(_ action: SimulatorAction, on udid: String, for client: UUID) async throws {
        let session = try await openSession(udid: udid)
        switch action {
        case .boot: try await session.boot()
        case .shutDown: try await session.shutDown()
        case .rotate(let clockwise): session.rotate(clockwise: clockwise)
        case .fold(let pose): session.fold(to: pose)
        case .navigate(let key): session.android?.navigate(key)
        case .setClipboard(let text): try await session.setClipboard(text)
        case .paste(let text): try await session.paste(text) { [weak self] in self?.held[client]?[udid]?.holdsCommand == true }
        case .setAppearance(let appearance): try await session.setAppearance(appearance)
        case .open(let url): try await session.open(url: url)
        case .saveScreenshot: try await session.saveScreenshot()
        case .startRecording: try session.startRecording()
        case .reconnect:
            session.android?.disconnect()
            session.screen.watch()
        }
    }

    private func openSession(udid: String) async throws -> SimulatorSession {
        guard let session = await session(udid: udid) else { throw SimulatorError("This simulator is no longer on this Mac.") }
        return session
    }

    /// The bezels Xcode has for a simulator.
    func chrome(of udid: String) async throws -> SimulatorReply {
        let session = try await openSession(udid: udid)
        guard let device = session.simDevice else { return .chrome(nil, inner: nil) }
        return .chrome(.read(for: device, screen: session.screen.mainPointSize),
                       inner: session.device.isFoldable ? .readInner(for: device) : nil)
    }
}

/// The finger, keys and buttons an app has down in a simulator.
struct HeldInput {
    private var touch: SimulatorInputEvent?
    private var keys: Set<UInt16> = []
    private var buttons: Set<SimulatorInputEvent.Button> = []

    /// Whether either ⌘ is down.
    var holdsCommand: Bool { !keys.isDisjoint(with: [0x37, 0x36]) }

    /// What lets go of everything.
    var releases: [SimulatorInputEvent] {
        (touch.map { [$0] } ?? []) + keys.map { .key($0, down: false) } + buttons.map { .button($0, down: false) }
    }

    func isReleased(by event: SimulatorInputEvent) -> Bool {
        switch event {
        case .touch(.ended, _, _): touch != nil
        case .key(let key, down: false): keys.contains(key)
        case .button(let button, down: false): buttons.contains(button)
        default: false
        }
    }

    func after(_ event: SimulatorInputEvent) -> HeldInput {
        var held = self
        switch event {
        case .touch(.ended, _, _): held.touch = nil
        case .touch(_, let point, let second): held.touch = .touch(.ended, at: point, second: second)
        case .key(let key, let down): if down { held.keys.insert(key) } else { held.keys.remove(key) }
        case .button(let button, let down): if down { held.buttons.insert(button) } else { held.buttons.remove(button) }
        case .press: break
        }
        return held
    }
}

/// Sends a simulator's pictures to one view of an app, only the newest while
/// the app is behind.
final class SimulatorFeed {
    /// Takes a picture to the view, and calls `taken` once the view shows the next one.
    typealias Send = (_ picture: IOSurface, _ taken: @escaping @Sendable () -> Void) -> Void

    private weak var screen: SimulatorScreen?
    private let send: Send
    private var viewer: UUID?
    private var untaken = 0
    private var isBehind = false

    init(of screen: SimulatorScreen, send: @escaping Send) {
        (self.screen, self.send) = (screen, send)
        viewer = screen.addViewer { [weak self] in self?.sendLatest() }
    }

    isolated deinit {
        if let viewer { screen?.removeViewer(viewer) }
    }

    private func sendLatest() {
        guard let screen, let picture = screen.surface else { return }
        guard untaken < 3 else { return isBehind = true }
        isBehind = false
        untaken += 1
        // Android's decoder draws into it again once nothing holds it.
        nonisolated(unsafe) let held = screen.frameBuffer
        send(picture) { [weak self] in
            withExtendedLifetime(held) {}
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.untaken -= 1
                    if self.isBehind { self.sendLatest() }
                }
            }
        }
    }
}

extension SimulatorSession {
    /// The simulator as its tab in the app shows it.
    var state: SimulatorState {
        SimulatorState(device: device, pointSize: screen.pointSize, screenTurns: screenTurns, showsInnerScreen: showsInnerScreen,
                       isChangingPower: isChangingPower, isStarting: isStarting, isOpening: isOpening, isRecording: isRecording,
                       isConnecting: android?.connecting == true, problem: android?.problem)
    }

    func take(_ event: SimulatorInputEvent) {
        switch event {
        case .touch(let phase, let point, let second):
            input.touch(phase, at: point, second: second, edge: phase == .began && second == nil ? bottomEdge(at: point) : .none)
        case .key(let key, let down):
            if let usage = SimulatorKeys.usage(forMacKey: key) { input.key(usage, down: down) }
        case .button(let button, let down): input.press(button, down: down)
        case .press(let button): input.press(button)
        }
    }
}
