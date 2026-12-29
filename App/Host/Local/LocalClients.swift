import Foundation
import IOSurface
import OSLog

/// The apps on this Mac connected to the host, each over a connection of its
/// own, which the system checks is Diffs itself before it carries anything.
@MainActor
final class LocalClients {
    private let listener = LinkListener()
    private let server: HostServer
    private let service: MacService
    private var clients: [UUID: LocalLink] = [:]

    init(server: HostServer, lifecycle: HostLifecycle, alerts: AlertCenter) {
        self.server = server
        service = MacService(server: server, lifecycle: lifecycle)
        service.publish = { [weak self] event in self?.clients.values.forEach { $0.send(.event(event)) } }
        service.showFrame = { [weak self] surface, tab, viewer, taken in
            guard let client = self?.clients[viewer] else { return taken() }
            client.show(surface, ofTab: tab, taken: taken)
        }
        alerts.send = { [weak self] event in self?.service.publish(event) }
        lifecycle.onExit = { [weak self] in self?.close() }
    }

    func start() {
        service.start()
        listener.start { [weak self] channel in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.accept(LocalLink(channel)) } }
        }
    }

    /// Tells every app connected.
    func publish(_ event: MacEvent) { service.publish(event) }

    private func close() {
        listener.close()
        for client in clients.values { client.close() }
    }

    private func accept(_ link: LocalLink) {
        let id = UUID()
        var joined: ServerConnection?
        link.start { [weak self] frame in
            guard let self else { return }
            // The system checks what a connection brings rather than who opens
            // it, so only its first message shows that it's Diffs.
            let connection = joined ?? join(link, id: id)
            joined = connection
            switch frame {
            case .host(let frame):
                Task {
                    let reply = await self.server.handle(frame.request, from: connection, key: frame.key)
                    link.send(.host(.reply(id: frame.id, reply: reply)))
                }
            case .mac(let requestID, let request):
                if let reply = service.performNow(request, for: id) { return link.send(.reply(id: requestID, reply)) }
                Task {
                    let reply = await self.service.perform(request, for: id)
                    link.send(.reply(id: requestID, reply))
                }
            case .unknown:
                break
            }
        } onClose: { [weak self] in
            guard let self, clients.removeValue(forKey: id) != nil, let joined else { return }
            service.left(id)
            server.disconnect(joined)
        }
    }

    private func join(_ link: LocalLink, id: UUID) -> ServerConnection {
        let connection = server.connectLocally { [weak link] event in link?.send(.host(.event(event))) }
        clients[id] = link
        connection.sendHello(server.hello)
        for event in service.current { link.send(.event(event)) }
        return connection
    }
}

/// One app's end of the host. Reads and writes its connection off the main thread, in order.
private nonisolated final class LocalLink: @unchecked Sendable {
    /// An app that hung stops taking what it's sent. Past this much, it's
    /// dropped: it connects again once it's back, and gets everything afresh.
    private static let maxUntakenBytes = 256 * 1024 * 1024

    private let channel: LinkChannel
    private let logger = Logger(subsystem: "Diffs", category: "Local")
    /// Both only on the channel's queue.
    private var writer = HostCodec.Writer()
    private var untakenBytes = 0

    init(_ channel: LinkChannel) {
        self.channel = channel
    }

    @MainActor
    func start(onFrame: @escaping @MainActor (ClientLinkFrame) -> Void, onClose: @escaping @MainActor () -> Void) {
        channel.onData = { [channel, logger] data, taken in
            taken()
            guard let frame = try? HostCodec.decode(ClientLinkFrame.self, from: data, binary: true) else {
                logger.error("Couldn't read a frame from the app")
                return channel.close()
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onFrame(frame) } }
        }
        channel.onClose = { DispatchQueue.main.async { MainActor.assumeIsolated(onClose) } }
        channel.start()
    }

    func close() { channel.close() }

    func send(_ frame: ServerLinkFrame) {
        channel.queue.async { [self] in
            do {
                let data = if case .host(let frame) = frame {
                    try writer.encode(frame, with: { try HostCodec.encode(ServerLinkFrame.host($0), binary: true) })
                } else {
                    try HostCodec.encode(frame, binary: true)
                }
                guard let data else { return }
                untakenBytes += data.count
                guard untakenBytes <= Self.maxUntakenBytes else {
                    logger.error("The app stopped taking what it's sent; dropping it")
                    return channel.close()
                }
                // Back on the channel's queue.
                channel.send(data) { [weak self] in self?.untakenBytes -= data.count }
            } catch {
                logger.error("Couldn't send the app a frame: \(error.localizedDescription, privacy: .public)")
                channel.close()
            }
        }
    }

    func show(_ surface: IOSurface, ofTab tab: UUID, taken: @escaping @Sendable () -> Void) {
        channel.queue.async { [channel] in channel.send(surface, ofTab: tab, taken: taken) }
    }
}
