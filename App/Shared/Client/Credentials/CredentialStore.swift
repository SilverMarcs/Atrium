import Foundation

/// Where a client keeps its own identity, the hosts it's paired with and the
/// token each host issued it, in the Keychain.
@MainActor
protocol CredentialStore: AnyObject {
    /// This install, as it introduces itself when pairing. Its id is stable.
    var device: ClientDevice { get }
    var pairedHosts: [PairedHost] { get }
    func token(for host: PairedHost) -> String?
    /// An older iOS development build may have paired more recently than the App Store build.
    func legacyToken(for host: PairedHost) -> String?
    /// Adds or updates a host with its new token. Pairing the same host again
    /// keeps its place.
    func save(_ host: PairedHost, token: String) throws
    /// Migrates a token without replacing metadata received during authentication.
    func saveToken(_ token: String, for host: PairedHost) throws
    /// Updates a saved host's cached advertised metadata in place.
    func update(_ host: PairedHost)
    func forget(_ host: PairedHost)
}
