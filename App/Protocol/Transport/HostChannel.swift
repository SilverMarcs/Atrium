import Foundation

/// A reliable, ordered, message-oriented connection between a client and a
/// host. Implementations own reachability, framing and encryption, so neither
/// side depends on how bytes travel.
@MainActor
protocol HostChannel: AnyObject, Sendable {
    /// Called once the channel can carry messages.
    var onReady: (() -> Void)? { get set }
    var onMessage: (@MainActor (Data) async -> Void)? { get set }
    /// Called once, with a description when the channel failed rather than closed.
    var onClose: ((String?) -> Void)? { get set }

    func start()
    func send(_ data: Data, completion: @escaping @MainActor @Sendable () -> Void)
    func close()
}

extension HostChannel {
    func send(_ data: Data) {
        send(data, completion: {})
    }

    /// Limit how much of a large frame can queue up in Network.framework.
    func sendAndWait(_ data: Data) async {
        await withCheckedContinuation { continuation in
            send(data) { continuation.resume() }
        }
    }
}
