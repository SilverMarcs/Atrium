import Foundation
import IOSurface
import OSLog
import XPC

/// One end of an app's connection to the background host. Only carries
/// anything between copies of Diffs signed by this team: the system checks
/// the other process itself for every message. It has to be that check and
/// not a code signing requirement, which also looks at the program on disk: a
/// host still running after an update replaced it there would fail that.
nonisolated final class LinkChannel: @unchecked Sendable {
    /// Both on the channel's own queue, in order. Something counts as taken
    /// once `taken` is called, which the other end is told.
    var onData: (_ data: Data, _ taken: @escaping @Sendable () -> Void) -> Void = { $1() }
    var onSurface: (_ surface: IOSurface, _ tab: UUID, _ taken: @escaping @Sendable () -> Void) -> Void = { $2() }
    /// Once, when the other end is gone or `close()` was called.
    var onClose: () -> Void = {}

    private let connection: xpc_connection_t
    /// Runs the callbacks, and what's sent in the order it's sent in.
    let queue: DispatchQueue
    /// Both only on `queue`.
    private var isClosing = false
    private var isClosed = false

    private enum Key {
        static let data = "data", surface = "surface", tab = "tab"
    }

    /// Reaches the host, which launchd starts for the first message.
    convenience init() {
        self.init(xpc_connection_create_mach_service(HostLink.serviceName, nil, 0))
    }

    fileprivate init(_ connection: xpc_connection_t) {
        self.connection = connection
        queue = DispatchQueue(label: "Diffs host link", qos: .userInitiated)
        xpc_connection_set_target_queue(connection, queue)
    }

    /// Set the callbacks first.
    func start() {
        guard Self.requireSameApp(connection) else {
            // Nothing's carried unchecked.
            xpc_connection_set_event_handler(connection) { _ in }
            xpc_connection_activate(connection)
            return close()
        }
        xpc_connection_set_event_handler(connection) { [self] event in receive(event) }
        xpc_connection_activate(connection)
    }

    /// Once what's already on its way has left: closing at once can drop it,
    /// such as the reply of a host that was asked to restart. An end that
    /// hangs may never take it, so that only waits so long. Nothing that still
    /// comes in is carried.
    func close() {
        queue.async { [self] in
            isClosing = true
            xpc_connection_send_barrier(connection) { [self] in finish() }
            queue.asyncAfter(deadline: .now() + 1) { [self] in finish() }
        }
    }

    /// Call it on `queue`.
    func send(_ data: Data, taken: (@Sendable () -> Void)? = nil) {
        let message = xpc_dictionary_create(nil, nil, 0)
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            xpc_dictionary_set_data(message, Key.data, base, bytes.count)
        }
        send(message, taken: taken)
    }

    func send(_ surface: IOSurface, ofTab tab: UUID, taken: @escaping @Sendable () -> Void) {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(message, Key.surface, IOSurfaceCreateXPCObject(surface))
        xpc_dictionary_set_string(message, Key.tab, tab.uuidString)
        send(message, taken: taken)
    }

    private func send(_ message: xpc_object_t, taken: (@Sendable () -> Void)?) {
        if let taken {
            // Also called when the other end is gone, which won't look at it any more.
            xpc_connection_send_message_with_reply(connection, message, queue) { _ in taken() }
        } else {
            xpc_connection_send_message(connection, message)
        }
    }

    private func receive(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_DICTIONARY else {
            // The other end is gone. A connection to a mach service would
            // reach the next host with the next message, but that one knows
            // nothing of what this one followed.
            return finish()
        }
        guard !isClosing, !isClosed else { return }
        let reply = xpc_dictionary_create_reply(event)
        nonisolated(unsafe) let (connection, answer) = (connection, reply)
        let taken: @Sendable () -> Void = { if let answer { xpc_connection_send_message(connection, answer) } }
        var length = 0
        if let bytes = xpc_dictionary_get_data(event, Key.data, &length) {
            onData(Data(bytes: bytes, count: length), taken)
        } else if let object = xpc_dictionary_get_value(event, Key.surface), let surface = IOSurfaceLookupFromXPCObject(object),
                  let tab = xpc_dictionary_get_string(event, Key.tab).flatMap({ UUID(uuidString: String(cString: $0)) }) {
            onSurface(surface as IOSurface, tab, taken)
        } else {
            taken()
        }
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        xpc_connection_cancel(connection)
        onClose()
        (onData, onSurface, onClose) = ({ $1() }, { $2() }, {})
    }

    fileprivate static func requireSameApp(_ connection: xpc_connection_t) -> Bool {
        let status = xpc_connection_set_peer_team_identity_requirement(connection, HostLink.bundleIdentifier)
        if status != 0 { Logger(subsystem: "Diffs", category: "Local").fault("Couldn't require the same app at the other end: \(status)") }
        return status == 0
    }
}

/// The host's end: takes the connections of this Mac's apps.
nonisolated final class LinkListener: @unchecked Sendable {
    private let listener = xpc_connection_create_mach_service(
        HostLink.serviceName, DispatchQueue(label: "Diffs host listener"), UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))

    func start(_ accept: @escaping (LinkChannel) -> Void) {
        xpc_connection_set_event_handler(listener) { event in
            guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
            accept(LinkChannel(event as xpc_connection_t))
        }
        xpc_connection_activate(listener)
    }

    func close() { xpc_connection_cancel(listener) }
}
