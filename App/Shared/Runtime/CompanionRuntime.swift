import Foundation

/// A companion sends T3 frames through its authenticated device channel.
@MainActor
final class CompanionRuntime {
    private weak var connection: RemoteHostConnection?
    private var web: T3WebClient?
    private var terminals = CompanionTerminals()
    private lazy var session = T3Session(
        send: { [weak self] in self?.web?.send($0) },
        update: { [weak self] in self?.receive($0) },
        failed: { [weak self] in self?.connection?.runtimeFailed($0) }
    )

    init(connection: RemoteHostConnection) throws {
        self.connection = connection
        web = try T3WebClient(
            transport: { [weak connection] in connection?.sendFrame($0) },
            output: session.receive,
            failed: { [weak connection] in connection?.runtimeFailed($0) }
        )
        session.awaitSnapshot()
    }

    func stop() {
        connection = nil
        web?.stop()
        web = nil
        session.stop()
    }

    func receive(_ packet: Data) { web?.receive(packet) }

    private func receive(_ update: T3Update) {
        if let event = update.event { connection?.onT3?(event) }
        if let terminal = update.terminal, let event = terminals.receive(terminal) {
            connection?.onEvent?(event)
        }
    }

    func call(_ request: T3Action, key: UUID? = nil) async throws -> HostReply {
        try await session.call(request, key: key)
    }

    func console(_ workspace: UUID, _ command: UUID, _ output: WireCommandOutput) {
        if let event = terminals.follow(workspace, command, output, send: observeTerminal) {
            connection?.onEvent?(event)
        }
    }

    private func observeTerminal(_ terminal: T3Action) {
        do { try session.observe(terminal) }
        catch { connection?.runtimeFailed(error.localizedDescription) }
    }

    func observe(_ request: HostRequest) throws {
        switch request {
        case .subscribe(.commandOutput(let workspace, let command)):
            terminals.subscribe(workspace, command)
        case .unsubscribe(.commandOutput(let workspace, let command)):
            terminals.unsubscribe(workspace, command, send: observeTerminal)
        case .activity:
            try session.observe(request, latestActivity: true)
        default: break
        }
    }
}
