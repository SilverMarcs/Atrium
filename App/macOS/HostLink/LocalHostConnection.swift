import Foundation
import OSLog

/// The app's connection to the background host on its own Mac, over XPC. It
/// carries what any client sends, and what only this Mac's app does.
@MainActor
final class LocalHostConnection: HostConnection {
    var onReady: (() -> Void)?
    var onEvent: ((HostEvent) -> Void)?
    var onClose: ((String?) -> Void)?

    private nonisolated static let logger = Logger(subsystem: "Diffs", category: "Local")
    private let mac: MacHost
    private var channel: LinkChannel?
    private var opening: Task<Void, Never>?
    private var isReady = false
    private var pending: [UInt32: CheckedContinuation<HostReply, any Error>] = [:]
    private var pendingMac: [UInt32: (Result<MacReply, any Error>) -> Void] = [:]
    private var nextRequestID: UInt32 = 0

    /// How long the host has to answer before Diffs looks into why it doesn't.
    private static let patience: Duration = .seconds(15)

    init(mac: MacHost) {
        self.mac = mac
    }

    func start() {
        opening = Task { [weak self, mac] in
            let canRun = await mac.launcher.prepare()
            guard let self, !Task.isCancelled else { return }
            guard canRun else { return finish("The background host can’t run") }
            open()
            try? await Task.sleep(for: Self.patience)
            guard !Task.isCancelled, !isReady else { return }
            await mac.launcher.repair()
            finish("The background host doesn’t answer")
        }
    }

    private func open() {
        let channel = LinkChannel()
        self.channel = channel
        // Frames are read off the main thread, and handed over in order.
        channel.onData = { [weak self, weak channel] data, taken in
            guard let frame = try? HostCodec.decode(ServerLinkFrame.self, from: data, binary: true) else {
                Self.logger.error("Couldn't read a frame from the host")
                taken()
                channel?.close()
                return
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.receive(frame) }
                taken()
            }
        }
        channel.onSurface = { [weak mac] surface, id, taken in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let mac else { return taken() }
                    if let view = mac.simulators.view(id) { return view.show(surface, taken: taken) }
                    mac.browsers.show(surface, ofTab: id, taken: taken)
                }
            }
        }
        channel.onClose = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.channelClosed() } }
        }
        channel.start()
        // The host first hears of the connection with a message on it.
        mac.connect(self)
    }

    /// Closed before the host said anything, launchd may not know the host at all.
    private func channelClosed() {
        let reason = "The background host closed the connection"
        guard opening != nil, !isReady else { return finish(reason) }
        opening?.cancel()
        opening = Task { [mac] in
            await mac.launcher.repair()
            finish(reason)
        }
    }

    func request(_ request: HostRequest, key: UUID?) async throws -> HostReply {
        guard channel != nil else { throw HostClientError.notConnected }
        let id = nextID()
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            send(.host(ClientFrame(id: id, request: request, key: key))) { [weak self] message in
                self?.pending.removeValue(forKey: id)?.resume(throwing: HostClientError.rejected(message))
            }
        }
    }

    /// Sends a request at once, in order with the others, and hands over its
    /// reply once there is one.
    func send(_ request: MacRequest, onReply: @escaping (Result<MacReply, any Error>) -> Void) {
        let id = nextID()
        pendingMac[id] = { reply in
            if case .success(.failed(let message)) = reply { return onReply(.failure(HostClientError.rejected(message))) }
            onReply(reply)
        }
        send(.mac(id: id, request: request)) { [weak self] message in
            self?.pendingMac.removeValue(forKey: id)?(.failure(HostClientError.rejected(message)))
        }
    }

    /// Sends a request whose reply nobody waits for, in order with the others.
    func send(_ request: MacRequest) {
        send(.mac(id: nextID(), request: request))
    }

    private func send(_ frame: ClientLinkFrame, onFailure: @escaping @MainActor (String) -> Void = { _ in }) {
        guard let channel else { return }
        channel.queue.async {
            do {
                channel.send(try HostCodec.encode(frame, binary: true))
            } catch {
                Self.logger.error("Couldn't send the host a frame: \(error.localizedDescription, privacy: .public)")
                let message = error.localizedDescription
                DispatchQueue.main.async { MainActor.assumeIsolated { onFailure(message) } }
            }
        }
    }

    func close() { finish(nil, notifying: false) }

    private func nextID() -> UInt32 {
        nextRequestID &+= 1
        return nextRequestID
    }

    private func receive(_ frame: ServerLinkFrame) {
        switch frame {
        case .host(.reply(let id, let reply)):
            pending.removeValue(forKey: id)?.resume(returning: reply)
        case .host(.event(let event)):
            onEvent?(event)
            if case .hello = event, !isReady {
                isReady = true
                mac.launcher.hostAnswered()
                onReady?()
            }
        case .reply(let id, let reply):
            pendingMac.removeValue(forKey: id)?(.success(reply))
        case .event(let event):
            mac.receive(event)
        }
    }

    private func finish(_ reason: String?, notifying: Bool = true) {
        guard opening != nil else { return }
        opening?.cancel()
        opening = nil
        channel?.close()
        channel = nil
        mac.disconnect(self)
        // Each of these was sent, so the host may have acted on it.
        for continuation in pending.values { continuation.resume(throwing: HostClientError.disconnected) }
        let waiting = pendingMac.values
        pending.removeAll()
        pendingMac.removeAll()
        for onReply in waiting { onReply(.failure(HostClientError.disconnected)) }
        let onClose = onClose
        (onReady, onEvent, self.onClose) = (nil, nil, nil)
        if notifying { onClose?(reason) }
    }
}
