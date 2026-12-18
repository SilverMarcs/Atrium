import Foundation
import Security

/// T3 session credentials and the signing key live in Keychain. Only the
/// environment directory and the public registration identifiers go in defaults.
@MainActor
final class KeychainCredentialStore {
    let deviceName: String
    private let defaults: UserDefaults
    private let keychainService: String

    private static let pairedHostsKey = "t3.pairedEnvironments"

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

    var pairedHosts: [PairedHost] {
        defaults.data(forKey: Self.pairedHostsKey).flatMap { try? JSONDecoder().decode([PairedHost].self, from: $0) } ?? []
    }

    func token(for host: PairedHost) -> String? {
        guard case .found(let data) = keychainItem(for: host).read() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ host: PairedHost, token: String) throws {
        let status = keychainItem(for: host).save(Data(token.utf8))
        switch status {
        case errSecSuccess: break
        case errSecInteractionNotAllowed:
            throw HostClientError.rejected("Unlock this device and pair again with a fresh link.")
        case errSecMissingEntitlement:
            throw HostClientError.rejected("This build lacks Keychain access. Install a correctly signed build, then pair again.")
        default:
            throw HostClientError.rejected("Couldn’t save this pairing in Keychain (error \(status)).")
        }
        var hosts = pairedHosts
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
        } else { hosts.append(host) }
        store(hosts)
    }

    func forget(_ host: PairedHost) {
        keychainItem(for: host).delete()
        store(pairedHosts.filter { $0.id != host.id })
    }

    private func store(_ hosts: [PairedHost]) {
        if let data = try? JSONEncoder().encode(hosts) {
            defaults.set(data, forKey: Self.pairedHostsKey)
        }
    }

    private func keychainItem(for host: PairedHost) -> KeychainItem {
        KeychainItem(service: keychainService, account: "t3.session.\(host.id)")
    }
}
