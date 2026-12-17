import CryptoKit
import Foundation

/// A paired host reached through the relay or on the local network,
/// end-to-end encrypted against the key in its pairing link either way.
/// The local runtime owns T3 traffic. Only native extensions use ClientFrame.
@MainActor
final class RemoteHostConnection: HostConnection {
    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onT3: ((T3Event) -> Void)?
    var onClose: ((String?) -> Void)?

    /// The paired host the channel is encrypted for.
    private let host: PairedHost
    private let transport: any HostChannel
    private var channel: (any HostChannel)?
    private var pending: [UInt32: CheckedContinuation<HostReply, any Error>] = [:]
    private var runtime: CompanionRuntime?
    private var nextRequestID: UInt32 = 0

    init(host: PairedHost, over transport: any HostChannel) {
        self.host = host
        self.transport = transport
    }

    func start() {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: host.publicKey) else {
            onClose?("This pairing link isn’t valid.")
            return
        }
        let channel = NoiseChannel(
            inner: transport,
            role: .initiator(responderStatic: key),
            prologue: PairingLink.prologue(hostID: host.hostID)
        )
        self.channel = channel
        channel.onMessage = { [weak self] data in self?.receive(data) }
        channel.onClose = { [weak self] reason in self?.finish(reason) }
        channel.start()
    }

    func execute(_ action: T3Action, key: UUID?) async throws -> HostReply {
        guard let runtime else { throw HostClientError.notConnected }
        return try await runtime.call(action, key: key)
    }

    func request(_ request: HostRequest) async throws -> HostReply {
        guard let channel else { throw HostClientError.notConnected }
        try runtime?.observe(request)
        nextRequestID &+= 1
        let id = nextRequestID
        let data = try HostCodec.encode(ClientFrame(id: id, request: request))
        let reply: HostReply = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            channel.send(data)
        }
        switch (request, reply) {
        case (.authenticate, .done), (.pair, .paired):
            guard self.channel != nil else { throw HostClientError.disconnected }
            runtime = try CompanionRuntime(connection: self)
        case (_, .reconnect):
            close()
            throw HostClientError.disconnected
        default: break
        }
        return reply
    }

    func close() {
        finish(nil, notifying: false)
    }

    func sendFrame(_ data: Data) { channel?.send(data) }

    func runtimeFailed(_ message: String) { finish(message) }

    private func receive(_ data: Data) {
        if T3Frame.matches(data) {
            runtime?.receive(data)
            return
        }
        guard let frame = try? HostCodec.decode(ServerFrame.self, from: data) else { return }
        switch frame {
        case .reply(let id, let reply):
            pending.removeValue(forKey: id)?.resume(returning: reply)
        case .event(.commandOutput(let workspace, let command, let output)):
            runtime?.console(workspace, command, output)
        case .event(.hello(let hello)):
            onEvent?(.hello(hello))
            guard hello.protocolVersion == HostProtocol.version else {
                finish(hello.protocolVersion < HostProtocol.version
                    ? "Update Diffs on the host Mac to connect."
                    : "Update Diffs on this device to connect.")
                return
            }
            let ready = onReady
            onReady = nil
            ready?()
        case .event(let event):
            onEvent?(event)
        }
    }

    private func finish(_ reason: String?, notifying: Bool = true) {
        guard let channel else { return }
        self.channel = nil
        runtime?.stop()
        runtime = nil
        channel.onClose = nil
        channel.close()
        // Each of these was sent, so the host may have acted on it.
        for continuation in pending.values {
            continuation.resume(throwing: HostClientError.disconnected)
        }
        pending.removeAll()
        let onClose = onClose
        onReady = nil
        onEvent = nil
        onT3 = nil
        self.onClose = nil
        if notifying { onClose?(reason) }
    }
}
