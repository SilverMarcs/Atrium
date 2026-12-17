import Foundation

/// Attach a host to its T3 channel. The T3 supervisor owns transport retries.
@MainActor
final class HostLink {
    weak var client: HostClient?
    private let loopback: (@MainActor () -> any HostConnection)?
    private var pairingCode: String?
    private(set) var hasLiveTasks = false
    private var active: (any HostConnection)?

    init(pairingCode: String? = nil, loopback: (@MainActor () -> any HostConnection)? = nil) {
        self.pairingCode = pairingCode
        self.loopback = loopback
    }

    var isPairing: Bool { pairingCode != nil }

    func connected() throws -> any HostConnection {
        guard let active, client?.isConnected == true else { throw HostClientError.notConnected }
        return active
    }

    func start() {
        guard let client, active == nil else { return }
        let connection: any HostConnection
        if let loopback {
            connection = loopback()
        } else if let host = client.pairedHost, let connections = client.connections {
            connection = RemoteHostConnection(host: host, credentials: connections.credentials, code: pairingCode) { [weak client] in
                client?.linkChanged(.connecting)
            }
        } else { return }
        active = connection
        client.linkChanged(.connecting)
        connection.onT3 = { [weak self, weak connection] event in
            guard let self, let connection, active === connection else { return }
            if case .tasks = event { hasLiveTasks = true }
            self.client?.apply(event)
        }
        connection.onEvent = { [weak self, weak connection] event in
            guard let self, let connection, active === connection else { return }
            self.client?.apply(event)
        }
        connection.onReady = { [weak self, weak connection] in
            guard let self, let connection, active === connection, let client = self.client else { return }
            if isPairing {
                pairingCode = nil
                client.connections?.didPair(client)
            }
            client.linkChanged(.connected)
        }
        connection.onClose = { [weak self, weak connection] reason in
            guard let self, let connection, active === connection else { return }
            failed(reason ?? "Connection lost")
        }
        connection.start()
    }

    func stop() {
        let old = active
        active = nil
        hasLiveTasks = false
        old?.close()
    }

    func retryNow() {
        guard client?.isConnected == false else { return }
        if let remote = active as? RemoteHostConnection { return remote.retry() }
        start()
    }

    private func failed(_ message: String) {
        guard let client else { return }
        stop()
        if isPairing {
            client.connections?.pairingFailed(client, message: message)
            return
        }
        client.linkChanged(.offline(message))
    }
}
