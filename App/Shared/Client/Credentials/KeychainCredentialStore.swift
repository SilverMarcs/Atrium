import Foundation
import Security

/// Where a client keeps its own identity, the hosts it's paired with and the
/// token each host issued it. Tokens live in the Keychain; the hosts' relay
/// IDs and public keys and this install's device id are not secret, so they
/// live in user defaults.
@MainActor
final class KeychainCredentialStore {
    private let deviceName: String
    private let defaults = UserDefaults.standard
    private let keychainService = KeychainItem.service("client")

    private static let pairedHostsKey = "pairedHosts"
    private static let deviceIDKey = "clientDeviceID"

    /// - Parameter deviceName: What paired hosts list this device as.
    init(deviceName: String) {
        self.deviceName = deviceName
    }

    /// This install, as it introduces itself when pairing. Its id is stable.
    var device: ClientDevice {
        ClientDevice(id: deviceID, name: deviceName)
    }

    var pairedHosts: [PairedHost] {
        defaults.data(forKey: Self.pairedHostsKey).flatMap { try? JSONDecoder().decode([PairedHost].self, from: $0) } ?? []
    }

    func token(for host: PairedHost) -> String? {
        #if os(macOS) && DEBUG
        return defaults.string(forKey: debugTokenKey(for: host))
        #else
        guard case .found(let data) = keychainItem(for: host).read() else { return nil }
        return String(data: data, encoding: .utf8)
        #endif
    }

    /// Adds or updates a host with its new token. Pairing the same host again
    /// keeps its place.
    func save(_ host: PairedHost, token: String) throws {
        #if os(macOS) && DEBUG
        defaults.set(token, forKey: debugTokenKey(for: host))
        #else
        let status = keychainItem(for: host).save(Data(token.utf8))
        guard status == errSecSuccess else {
            throw PairingError(message: "Couldn’t save the pairing in Keychain (\(status)).")
        }
        #endif
        store(pairedHosts.adding(host))
    }

    /// Updates a saved host's cached advertised metadata in place.
    func update(_ host: PairedHost) {
        store(pairedHosts.updating(host))
    }

    func forget(_ host: PairedHost) {
        #if DEBUG
        defaults.removeObject(forKey: debugTokenKey(for: host))
        #endif
        #if !(os(macOS) && DEBUG)
        keychainItem(for: host).delete()
        #endif
        store(pairedHosts.filter { $0.id != host.id })
    }

    private func store(_ hosts: [PairedHost]) {
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: Self.pairedHostsKey)
        }
    }

    /// Mac development builds keep tokens in their own defaults, away from the Keychain.
    private func debugTokenKey(for host: PairedHost) -> String { "debug.deviceToken.\(host.id)" }

    private func keychainItem(for host: PairedHost) -> KeychainItem {
        KeychainItem(service: keychainService, account: "deviceToken.\(host.id)")
    }

    private var deviceID: UUID {
        if let stored = defaults.string(forKey: Self.deviceIDKey).flatMap(UUID.init(uuidString:)) {
            return stored
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Self.deviceIDKey)
        return id
    }
}
