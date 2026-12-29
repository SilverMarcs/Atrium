import CryptoKit
import Foundation

/// Opens the Noise NK handshake using the host's static key. The relay sees
/// only ciphertext. Handshake and callbacks stay on the main actor, while
/// the separate session does the bulk work in both directions.
@MainActor
final class NoiseChannel<Incoming: Decodable & Sendable> {
    var onReady: (() -> Void)?
    var onMessage: ((Incoming) -> Void)?
    var onClose: ((String?) -> Void)?

    /// Enabled only after the peer advertises support and authenticates.
    var binary = false
    private let inner: any HostChannel
    private var handshake: NoiseHandshake
    private let isInitiator: Bool
    private var session: NoiseSession?
    private var sending: Task<Void, Never>?
    private typealias Write = @MainActor () async -> Void
    private var foreground: [Write] = []
    private var media: [Write] = []
    private var isClosed = false

    init(inner: any HostChannel, role: NoiseHandshake.Role, prologue: Data) {
        self.inner = inner
        handshake = NoiseHandshake(role: role, prologue: prologue)
        if case .initiator = role { isInitiator = true } else { isInitiator = false }
    }

    func start() {
        inner.onReady = { [weak self] in self?.innerReady() }
        inner.onMessage = { [weak self] data in await self?.receive(data) }
        inner.onClose = { [weak self] reason in self?.finish(reason) }
        inner.start()
    }

    /// Prioritize control and transcript frames over independent media
    /// replies. Select the next whole frame before encoding or encryption.
    func send(_ frame: some Encodable & Sendable, isMedia: Bool = false, rejected: ((String) -> Void)? = nil) {
        guard let session, !isClosed else { return }
        let write: Write = { [weak self, binary] in
            guard let self, !isClosed else { return }
            do {
                try await session.write(frame, binary: binary, to: inner)
            } catch let error as HostCodec.TooLarge {
                // No part of an oversized request was sent.
                if let rejected { rejected(error.localizedDescription) }
                else { finish(error.localizedDescription) }
            } catch {
                fail()
            }
        }
        if isMedia { media.append(write) } else { foreground.append(write) }
        guard sending == nil else { return }
        sending = Task { [weak self] in
            while let self, !isClosed, !foreground.isEmpty || !media.isEmpty {
                let next = foreground.isEmpty ? media.removeFirst() : foreground.removeFirst()
                await next()
            }
            self?.sending = nil
        }
    }

    func close() {
        finish(nil)
    }

    private func innerReady() {
        guard isInitiator else { return }
        do {
            inner.send(try handshake.initiatorMessage())
        } catch {
            fail()
        }
    }

    private func receive(_ data: Data) async {
        guard !isClosed else { return }
        do {
            if let session {
                if let frame = try await session.read(Incoming.self, data, binary: binary) {
                    onMessage?(frame)
                }
            } else if isInitiator {
                let (send, receive) = try handshake.finish(with: data)
                session = NoiseSession(send: send, receive: receive)
                onReady?()
            } else {
                let (reply, send, receive) = try handshake.respond(to: data)
                inner.send(reply)
                session = NoiseSession(send: send, receive: receive)
                onReady?()
            }
        } catch {
            fail()
        }
    }

    private func fail() {
        finish("The secure connection couldn’t be verified. Pair with this host again.")
    }

    private func finish(_ reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        foreground.removeAll()
        media.removeAll()
        sending?.cancel()
        sending = nil
        session = nil
        let onClose = onClose
        onReady = nil
        onMessage = nil
        self.onClose = nil
        inner.close()
        onClose?(reason)
    }
}

/// One reader and one writer, each consuming its cipher in wire order. The
/// transport waits for a read to return before it receives the next message.
private actor NoiseSession {
    private var sendCipher: NoiseCipherState
    private var receiveCipher: NoiseCipherState
    private var incoming = FrameBuffer()
    private var writer = HostCodec.Writer()

    init(send: NoiseCipherState, receive: NoiseCipherState) {
        sendCipher = send
        receiveCipher = receive
    }

    func write(_ frame: some Encodable & Sendable, binary: Bool, to channel: any HostChannel) async throws {
        guard let data = try writer.encode(frame, binary: binary) else { return }
        var packets = FramePackets(data, binary: binary)
        while let packet = packets.next() {
            try Task.checkCancellation()
            let sealed = try sendCipher.encrypt(packet)
            await channel.sendAndWait(sealed)
        }
    }

    func read<Value: Decodable & Sendable>(_ type: Value.Type, _ data: Data, binary: Bool) throws -> Value? {
        let message = try receiveCipher.decrypt(data)
        guard let frame = try incoming.append(message, binary: binary) else { return nil }
        return try HostCodec.decode(type, from: frame, binary: binary)
    }
}
