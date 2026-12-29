import Foundation
import OSLog

/// How this Mac's apps reach the background host: an XPC service launchd
/// starts on demand, which only answers copies of Diffs signed by the same
/// team. Both sides send link frames as binary property lists, in order, over
/// a `LinkChannel`.
///
/// The two sides can be different versions for a while, as after an update
/// replaces the app under a host that's still busy, so everything decodes
/// leniently: a request the host doesn't know fails, an event the app doesn't
/// know is ignored.
nonisolated enum HostLink {
    static let team = "J52QUTREBS"

    /// Opens the app to check for updates, which only it can install.
    static let checkForUpdatesURL = URL(string: "diffs://check-for-updates")!

    static var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? "com.SilverMarcs.Atrium" }

    /// The launch agent's label, which also names its property list.
    static var agentLabel: String { bundleIdentifier + ".host" }

    /// Starts with the team, as an app group's services must, so a sandboxed
    /// app in the team's group could use it too.
    static var serviceName: String { "\(team).\(agentLabel)" }

    // MARK: - Stopping

    private static let stoppedKey = "host.isStopped"

    /// The user stopped the host for good, so login doesn't start it again;
    /// opening Diffs does.
    static var isStopped: Bool {
        get { UserDefaults.standard.bool(forKey: stoppedKey) }
        set { UserDefaults.standard.set(newValue, forKey: stoppedKey) }
    }
}

/// What the app sends: a request any client could make, or one only this
/// Mac's own app can.
nonisolated enum ClientLinkFrame: Codable, Sendable {
    case host(ClientFrame)
    case mac(id: UInt32, request: MacRequest)
    case unknown

    private enum CodingKeys: String, CodingKey { case host, id, mac }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let frame = try container.decodeIfPresent(ClientFrame.self, forKey: .host) {
            self = .host(frame)
        } else if let id = try container.decodeIfPresent(UInt32.self, forKey: .id) {
            self = .mac(id: id, request: container.known(MacRequest.self, forKey: .mac) ?? .unknown)
        } else {
            self = .unknown
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .host(let frame): try container.encode(frame, forKey: .host)
        case .mac(let id, let request):
            try container.encode(id, forKey: .id)
            try container.encode(request, forKey: .mac)
        case .unknown: break
        }
    }
}

nonisolated enum ServerLinkFrame: Codable, Sendable {
    case host(ServerFrame)
    case reply(id: UInt32, MacReply)
    case event(MacEvent)

    private enum CodingKeys: String, CodingKey { case host, id, reply, event }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let frame = try container.decodeIfPresent(ServerFrame.self, forKey: .host) {
            self = .host(frame)
        } else if let id = try container.decodeIfPresent(UInt32.self, forKey: .id) {
            self = .reply(id: id, container.known(MacReply.self, forKey: .reply) ?? .unknown)
        } else {
            self = .event(container.known(MacEvent.self, forKey: .event) ?? .unknown)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .host(let frame): try container.encode(frame, forKey: .host)
        case .reply(let id, let reply):
            try container.encode(id, forKey: .id)
            try container.encode(reply, forKey: .reply)
        case .event(let event): try container.encode(event, forKey: .event)
        }
    }
}

private extension KeyedDecodingContainer {
    /// What the other side sent, unless this version can't read it. A field
    /// the other side is too old to send looks the same, so it's logged.
    nonisolated func known<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        do {
            return try decode(type, forKey: key)
        } catch {
            Logger(subsystem: "Diffs", category: "Local").error("Couldn't read a \(T.self): \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
