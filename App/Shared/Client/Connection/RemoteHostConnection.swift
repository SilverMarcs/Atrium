import Foundation

/// Both Apple companions run T3 directly. Swift never forwards RPC frames.
@MainActor
final class RemoteHostConnection: HostConnection {
    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onT3: ((T3Event) -> Void)?
    var onClose: ((String?) -> Void)?
    private let host: PairedHost
    private let credentials: KeychainCredentialStore
    private var code: String?
    private let reconnecting: () -> Void
    private var ready = false
    // A failed replacement pairing must not overwrite a working session.
    private var pendingCredential: String?
    private var web: T3WebClient?
    private lazy var session = T3Session(
        send: { [weak self] in self?.web?.send($0) },
        update: { [weak self] in self?.receive($0) },
        failed: { [weak self] in self?.onClose?($0) }
    )

    init(host: PairedHost, credentials: KeychainCredentialStore, code: String?, reconnecting: @escaping () -> Void) {
        self.reconnecting = reconnecting
        self.host = host
        self.credentials = credentials
        self.code = code
    }

    func start() {
        #if os(iOS)
        let label = PushSubscriptions.shared.clientLabel(credentials.deviceName, host: host)
        let type = "mobile"
        #else
        let label = credentials.deviceName
        let type = "desktop"
        #endif
        var options = ["label": "Diffs " + label, "deviceType": type]
        if let code { options["pairingCode"] = code }
        else if let saved = credentials.token(for: host) { options["saved"] = saved }
        else { onClose?("Unlock your device to access the saved T3 session."); return }
        do {
            web = try T3WebClient(origin: host.origin, environmentID: host.id, options: options,
                service: { [weak self] method, value in
                    guard let self, web != nil else { throw CancellationError() }
                    guard method == "saveCredential", let value else { throw CocoaError(.featureUnsupported) }
                    if code != nil { pendingCredential = value }
                    else { try credentials.save(host, token: value) }
                    return ""
                }, output: session.receive, failed: { [weak self] in self?.onClose?($0) })
            if code != nil { session.awaitSnapshot() }
        } catch { onClose?(error.localizedDescription) }
    }

    private func receive(_ update: T3Update) {
        if update.reconnecting == true {
            ready = false
            reconnecting()
            return
        }
        if update.snapshot != nil, let pendingCredential {
            do { try credentials.save(host, token: pendingCredential) }
            catch { onClose?(error.localizedDescription); return }
            self.pendingCredential = nil
            code = nil
        }
        if let event = update.commandEvent { onEvent?(event) }
        if let event = update.event { onT3?(event) }
        if !ready, update.snapshot != nil {
            ready = true
            onReady?()
        }
    }

    func execute(_ action: T3Action, key: UUID?) async throws -> HostReply {
        try await session.call(action, key: key)
    }

    func request(_ request: HostRequest) async throws -> HostReply {
        switch request {
        case .activity:
            try session.observe(request, latestActivity: true)
            return .done
        case .subscribe(.directory(let id, let path)):
            onEvent?(.directoryChanged(workspaceID: id, path: path))
            return .done
        case .subscribe(.file), .unsubscribe(.file), .unsubscribe(.directory):
            return .done
        case .localFile(let workspaceID, let file):
            guard case .resolveLink = file else { return .hostOnly }
            return try await session.call(T3Action.files(workspaceID: workspaceID, request: file))
        default: return try await session.call(request)
        }
    }

    func retry() { web?.retry() }

    func close() {
        onClose = nil
        web?.stop()
        web = nil
        session.stop()
    }
}
