import CryptoKit
import Foundation

/// A paired host reached through the relay or on the local network,
/// end-to-end encrypted against the key in its pairing link either way.
/// Every request gets the reply carrying its id.
@MainActor
final class RemoteHostConnection: HostConnection {
    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onClose: ((String?) -> Void)?

    /// The paired host the channel is encrypted for.
    private let host: PairedHost
    private let transport: any HostChannel
    private var channel: NoiseChannel<ServerFrame>?
    private var supportsBinary = false
    private var pending: [UInt32: CheckedContinuation<HostReply, any Error>] = [:]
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
        let channel = NoiseChannel<ServerFrame>(
            inner: transport,
            role: .initiator(responderStatic: key),
            prologue: PairingLink.prologue(hostID: host.hostID)
        )
        self.channel = channel
        channel.onReady = { [weak self] in self?.onReady?() }
        channel.onMessage = { [weak self] frame in self?.receive(frame) }
        channel.onClose = { [weak self] reason in self?.finish(reason) }
        channel.start()
    }

    func request(_ request: HostRequest, key: UUID?) async throws -> HostReply {
        guard let channel else { throw HostClientError.notConnected }
        nextRequestID &+= 1
        let id = nextRequestID
        let frame = ClientFrame(id: id, request: request, key: key)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            channel.send(frame) { [weak self] message in
                self?.pending.removeValue(forKey: id)?.resume(throwing: HostClientError.rejected(message))
            }
        }
    }

    func close() {
        finish(nil, notifying: false)
    }

    private func receive(_ frame: ServerFrame) {
        switch frame {
        case .reply(let id, let reply):
            // The hello and authentication exchange always travel as JSON.
            if supportsBinary {
                switch reply {
                case .done, .paired: channel?.binary = true
                default: break
                }
            }
            pending.removeValue(forKey: id)?.resume(returning: reply)
        case .event(let event):
            if case .hello(let hello) = event {
                supportsBinary = hello.protocolVersion >= HostProtocol.binaryFrameVersion
            }
            onEvent?(event)
        }
    }

    private func finish(_ reason: String?, notifying: Bool = true) {
        guard let channel else { return }
        self.channel = nil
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
        self.onClose = nil
        if notifying { onClose?(reason) }
    }
}
