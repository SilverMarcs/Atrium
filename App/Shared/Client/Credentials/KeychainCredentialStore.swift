import Foundation
import Security

/// The apps' credentials. Tokens live in the Keychain; the hosts' relay IDs
/// and public keys and this install's device id are not secret, so they live
/// in user defaults. On iOS, both sit where the share extension reads them too.
final class KeychainCredentialStore: CredentialStore {
    private let deviceName: String
    private let defaults: UserDefaults
    private let keychainService: String

    private static let pairedHostsKey = "pairedHosts"
    private static let deviceIDKey = "clientDeviceID"

    /// - Parameter deviceName: What paired hosts list this device as.
    init(
        deviceName: String,
        defaults: UserDefaults = .appGroup,
        keychainService: String = KeychainItem.service("client")
    ) {
        self.deviceName = deviceName
        self.defaults = defaults
        self.keychainService = keychainService
    }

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
        switch keychainItem(for: host).read() {
        case .found(let data):
            return String(data: data, encoding: .utf8)
        case .missing:
            guard let token = legacyToken(for: host) else { return nil }
            // A failed move leaves the original available for the next launch.
            try? saveToken(token, for: host)
            return token
        case .failed:
            return nil
        }
        #endif
    }

    func legacyToken(for host: PairedHost) -> String? {
        #if os(iOS)
        defaults.string(forKey: debugTokenKey(for: host))
        #else
        nil
        #endif
    }

    func save(_ host: PairedHost, token: String) throws {
        try saveToken(token, for: host)
        store(pairedHosts.adding(host))
    }

    func saveToken(_ token: String, for host: PairedHost) throws {
        #if os(macOS) && DEBUG
        defaults.set(token, forKey: debugTokenKey(for: host))
        #else
        let status = keychainItem(for: host).save(Data(token.utf8))
        guard status == errSecSuccess else {
            throw PairingError(message: "Couldn’t save the pairing in Keychain (\(status)).")
        }
        #if os(iOS)
        defaults.removeObject(forKey: debugTokenKey(for: host))
        #endif
        #endif
    }

    func update(_ host: PairedHost) {
        store(pairedHosts.updating(host))
    }

    func forget(_ host: PairedHost) {
        #if os(iOS) || DEBUG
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

    /// Used by Mac development builds and older iOS development builds.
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
