import Foundation

/// Local UI services or one direct T3 environment session.
@MainActor
protocol HostConnection: AnyObject {
    /// Called once the connection can carry requests.
    var onReady: (() -> Void)? { get set }
    /// Called with every event the host sends, starting with its hello.
    var onEvent: ((HostEvent) -> Void)? { get set }
    /// Projections from this device's T3 session.
    var onT3: ((T3Event) -> Void)? { get set }
    /// Called once, with a description when the connection failed rather than closed.
    var onClose: ((String?) -> Void)? { get set }

    func start()
    func request(_ request: HostRequest) async throws -> HostReply
    func execute(_ action: T3Action, key: UUID?) async throws -> HostReply
    func close()
}
