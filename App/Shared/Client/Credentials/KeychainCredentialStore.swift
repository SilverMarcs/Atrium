import Foundation

/// The apps' credentials. Tokens live in the Keychain; the hosts' relay IDs
/// and public keys and this install's device id are not secret, so they live
/// in user defaults.
final class KeychainCredentialStore: CredentialStore {
    private let deviceName: String
    private let defaults: UserDefaults
    private let keychainService: String

    private static let pairedHostsKey = "pairedHosts"
    private static let deviceIDKey = "clientDeviceID"

    /// - Parameter deviceName: What paired hosts list this device as.
    init(
        deviceName: String,
        defaults: UserDefaults = .standard,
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
        #if DEBUG
        return defaults.string(forKey: debugTokenKey(for: host))
        #else
        guard case .found(let data) = keychainItem(for: host).read() else { return nil }
        return String(data: data, encoding: .utf8)
        #endif
    }

    func save(_ host: PairedHost, token: String) {
        #if DEBUG
        defaults.set(token, forKey: debugTokenKey(for: host))
        #else
        keychainItem(for: host).save(Data(token.utf8))
        #endif
        store(pairedHosts.adding(host))
    }

    func update(_ host: PairedHost) {
        store(pairedHosts.updating(host))
    }

    func forget(_ host: PairedHost) {
        #if DEBUG
        defaults.removeObject(forKey: debugTokenKey(for: host))
        #else
        keychainItem(for: host).delete()
        #endif
        store(pairedHosts.filter { $0.id != host.id })
    }

    private func store(_ hosts: [PairedHost]) {
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: Self.pairedHostsKey)
        }
    }

    #if DEBUG
    /// Development builds keep tokens in their own defaults, away from the Keychain.
    private func debugTokenKey(for host: PairedHost) -> String { "debug.deviceToken.\(host.id)" }
    #endif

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
