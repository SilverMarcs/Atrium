import Foundation

/// One active transport and, during a relay handoff, one candidate. Only the
/// active transport may publish events or accept requests from the UI.
@MainActor
final class HostLink {
    weak var client: HostClient?
    private let loopback: (@MainActor () -> any HostConnection)?
    private var authentication: HostClient.Authentication
    private(set) var hasLiveTasks = false
    private var active: (any HostConnection)? {
        didSet { hasLiveTasks = false }
    }
    private var upgrade: (any HostConnection)?
    private var tryingLocal = false
    private var skipsLocal = false
    private var retry: Task<Void, Never>?
    private var failures = 0

    init(authentication: HostClient.Authentication, loopback: (@MainActor () -> any HostConnection)? = nil) {
        self.authentication = authentication
        self.loopback = loopback
    }

    var isPairing: Bool { if case .pair = authentication { true } else { false } }

    func connected() throws -> any HostConnection {
        guard let active, client?.isConnected == true else { throw HostClientError.notConnected }
        return active
    }

    func start() {
        guard let client, active == nil, upgrade == nil, retry == nil else { return }
        if !client.isLocal, client.connections?.hasNetwork == false {
            let reason = "No network connection"
            if isPairing { client.connections?.pairingFailed(client, message: reason) }
            else { client.linkChanged(.offline(reason)) }
            return
        }
        client.linkChanged(.connecting)
        if let loopback {
            open(loopback(), route: nil)
        } else if let host = client.pairedHost {
            if !skipsLocal, let endpoint = client.connections?.localEndpoint(for: client.id) {
                open(RemoteHostConnection(host: host, over: FramedChannel(endpoint: endpoint)), route: .localNetwork)
            } else {
                let relay = RelayClientChannel(hostID: client.id, waitsForHost: !isPairing)
                let transport = RemoteHostConnection(host: host, over: relay)
                relay.onHostOffline = { [weak self, weak transport] in
                    guard let self, let transport, active === transport else { return }
                    self.client?.linkChanged(.offline("Offline"))
                }
                open(transport, route: .relay)
            }
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
        let previous = active, candidate = upgrade
        active = nil
        upgrade = nil
        tryingLocal = false
        candidate?.close()
        previous?.close()
    }

    func retryNow() {
        guard let client, !client.isConnected else { return }
        failures = 0
        retry?.cancel()
        retry = nil
        // Waiting at the relay can outlive the network connection during suspension.
        if case .offline = client.state { stop() }
        start()
    }

    func localNetworkChanged() {
        skipsLocal = false
        guard let client, !isPairing, client.pairedHost != nil,
              client.connections?.isOnLocalNetwork(client.id) == true, !tryingLocal, upgrade == nil else { return }
        if client.isConnected {
            tryUpgrade()
        } else {
            stop()
            start()
        }
    }

    private func tryUpgrade() {
        guard let client, client.route == .relay, !skipsLocal, upgrade == nil,
              let host = client.pairedHost, let endpoint = client.connections?.localEndpoint(for: client.id) else { return }
        open(RemoteHostConnection(host: host, over: FramedChannel(endpoint: endpoint)), route: .localNetwork)
    }

    private func open(_ transport: any HostConnection, route: HostClient.Route?) {
        if active == nil {
            active = transport
            tryingLocal = route == .localNetwork
        } else {
            upgrade = transport
        }
        transport.onEvent = { [weak self, weak transport] event in
            guard let self, let transport, active === transport else { return }
            client?.apply(event)
        }
        transport.onT3 = { [weak self, weak transport] event in
            guard let self, let transport, active === transport else { return }
            if case .tasks = event { hasLiveTasks = true }
            client?.apply(event)
        }
        transport.onReady = { [weak self, weak transport] in
            Task { @MainActor in
                guard let self, let transport else { return }
                await self.authenticate(transport, route: route)
            }
        }
        transport.onClose = { [weak self, weak transport] reason in
            guard let transport else { return }
            self?.closed(transport, reason: reason)
        }
        transport.start()
    }

    private func authenticate(_ transport: any HostConnection, route: HostClient.Route?) async {
        guard let client, active === transport || upgrade === transport else { return }
        do {
            switch authentication {
            case .none:
                break
            case .pair(let secret):
                guard let credentials = client.connections?.credentials, let host = client.pairedHost else {
                    throw HostClientError.notConnected
                }
                let reply = try await transport.request(.pair(secret: secret, device: credentials.device))
                guard active === transport else { return }
                if case .failed(let message) = reply { throw HostClientError.rejected(message) }
                guard case .paired(let token) = reply else { throw HostClientError.unexpectedReply }
                try credentials.save(host, token: token)
                authentication = .token(token)
                client.connections?.didPair(client)
            case .token(let token):
                guard let device = client.connections?.credentials.device else { throw HostClientError.notConnected }
                let reply = try await transport.request(.authenticate(token: token, deviceID: device.id))
                if case .failed(let message) = reply { throw HostClientError.rejected(message) }
                guard case .done = reply else { throw HostClientError.unexpectedReply }
            }
            if upgrade === transport {
                let relay = active
                active = transport
                upgrade = nil
                tryingLocal = true
                relay?.close()
            }
            guard active === transport else { return }
            failures = 0
            client.linkChanged(.connected, route: route)
            tryUpgrade()
        } catch {
            if upgrade === transport {
                closed(transport, reason: error.localizedDescription)
                return
            }
            guard active === transport else { return }
            switch (authentication, error) {
            case (.pair, _):
                stop()
                client.connections?.pairingFailed(client, message: error.localizedDescription)
            case (.token, HostClientError.rejected(let message)):
                stop()
                client.linkChanged(.offline(message))
                client.connections?.forget(client, reason: message)
            default:
                closed(transport, reason: error.localizedDescription)
            }
        }
    }

    private func closed(_ transport: any HostConnection, reason: String?) {
        guard let client else { return }
        if upgrade === transport {
            upgrade = nil
            skipsLocal = true
            transport.close()
            if active != nil { return }
        } else if active === transport {
            active = nil
            transport.close()
            // The host may drop the relay just before direct authentication finishes.
            if upgrade != nil {
                client.linkChanged(.connecting)
                return
            }
            if tryingLocal {
                skipsLocal = true
                start()
                return
            }
        } else { return }

        let reason = reason ?? "Connection lost"
        ClientLog.info("Lost \(client.name): \(reason)")
        if isPairing {
            client.connections?.pairingFailed(client, message: reason)
            return
        }
        client.linkChanged(.offline(reason))
        guard client.connections?.hasNetwork != false else { return }
        let delay = Duration.seconds(min(2 << min(failures, 4), 30))
        failures += 1
        retry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.retry = nil
            self?.start()
        }
    }
}
