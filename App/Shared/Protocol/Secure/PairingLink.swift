import CryptoKit
import Foundation

/// What a host's pairing QR code or link carries: which host to reach through
/// the relay and the key that proves it's really that host, plus a one-time
/// secret that admits one client.
nonisolated struct PairingLink: Equatable, Sendable {
    var hostID: String
    var publicKey: Data
    var secret: String
    var hostName: String
    var hostIcon: HostIcon

    // Keep QR codes and copied links readable by released iOS clients until they accept diffs://.
    private static let pairingScheme = "atrium"

    static func accepts(_ url: URL) -> Bool { url.scheme == "diffs" || url.scheme == pairingScheme }

    private static let version = "3"

    var url: URL? {
        var components = URLComponents()
        components.scheme = Self.pairingScheme
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: Self.version),
            URLQueryItem(name: "host", value: hostID),
            URLQueryItem(name: "key", value: publicKey.base64URLEncodedString()),
            URLQueryItem(name: "secret", value: secret),
            URLQueryItem(name: "name", value: hostName),
            URLQueryItem(name: "icon", value: hostIcon.rawValue),
        ]
        return components.url
    }

    init(hostID: String, publicKey: Data, secret: String, hostName: String, hostIcon: HostIcon = .default) {
        self.hostID = hostID
        self.publicKey = publicKey
        self.secret = secret
        self.hostName = hostName
        self.hostIcon = hostIcon
    }

    init?(url: URL) {
        guard Self.accepts(url), url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("v") == Self.version,
              let hostID = value("host"), !hostID.isEmpty,
              let publicKey = value("key").flatMap(Data.init(base64URLEncoded:)), publicKey.count == 32,
              let secret = value("secret"), !secret.isEmpty else { return nil }
        self.init(
            hostID: hostID,
            publicKey: publicKey,
            secret: secret,
            hostName: value("name") ?? "Mac",
            hostIcon: value("icon").flatMap(HostIcon.init(rawValue:)) ?? .default
        )
    }

    /// Binds the handshake to this host, so a key captured for one host can't be replayed for another.
    static func prologue(hostID: String) -> Data {
        Data("atrium-companion-relay-v1:\(hostID)".utf8)
    }
}
