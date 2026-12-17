import Foundation

/// Tracks subscriptions and sends each client incremental updates.
@MainActor
final class ServerConnection {
    let id = UUID()
    let isLocal: Bool
    private(set) var device: ClientDevice?
    private(set) var topics: Set<HostTopic> = []
    /// Whether this client has said if it's in the foreground, which makes it
    /// one that alerts are routed by.
    var activity: ClientActivity?
    var reportsActivity: Bool { activity != nil }
    var tunnel: T3Tunnel?
    private var sentOutputs: [HostTopic: WireCommandOutput] = [:]
    private let send: (HostEvent) -> Void
    private let closeChannel: () -> Void

    var isAuthenticated: Bool { isLocal || device != nil }

    init(isLocal: Bool, send: @escaping (HostEvent) -> Void, close: @escaping () -> Void = {}) {
        self.isLocal = isLocal
        self.send = send
        closeChannel = close
    }

    func authenticated(as device: ClientDevice) {
        self.device = device
    }

    func close() {
        tunnel?.stop()
        tunnel = nil
        closeChannel()
    }

    func subscribe(_ topic: HostTopic) {
        topics.insert(topic)
        if case .commandOutput = topic { sentOutputs[topic] = nil }
    }

    func unsubscribe(_ topic: HostTopic) {
        topics.remove(topic)
        if case .commandOutput = topic { sentOutputs[topic] = nil }
    }

    func sendHello(_ hello: HostHello) {
        send(.hello(hello))
    }

    /// Sends a topic's latest state, if this client follows it.
    func deliver(_ event: HostEvent, for topic: HostTopic) {
        guard isAuthenticated, topics.contains(topic) else { return }
        switch event {
        case .commandOutput(let workspaceID, let commandID, var output) where !isLocal:
            // T3 streams the live screen to each device. Send only the run
            // identity and prefix until the final console snapshot is ready.
            if let run = output.live {
                output = WireCommandOutput(id: run.runID, live: run)
            }
            guard sentOutputs[topic] != output else { return }
            sentOutputs[topic] = output
            send(.commandOutput(workspaceID: workspaceID, commandID: commandID, output: output))
        default:
            send(event)
        }
    }
}
