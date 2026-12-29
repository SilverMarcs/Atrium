import CryptoKit
import Foundation

/// This host's long-term key. Its public half travels in pairing links; its
/// private half stays in the Keychain and proves to a client that it reached
/// this host, whatever relays the connection. Its hash names the host
/// everywhere, including to its own Mac's app.
///
/// The host and the app both read it, and whichever comes first on a new Mac
/// makes it, so the app knows its host by ID before the host is up.
@MainActor
enum HostIdentity {
    /// The Keychain couldn't answer. The key may well be there, so nothing makes
    /// a new one in its place: that would unpair every device.
    struct Unreadable: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "The Keychain couldn’t be read (\(status))." }
    }

    private static let item = KeychainItem(service: KeychainItem.service("companion"), account: "relayIdentity")
    private static var loaded: Curve25519.KeyAgreement.PrivateKey?

    /// The key, once `load()` has read it, which the host does before anything else.
    static var privateKey: Curve25519.KeyAgreement.PrivateKey {
        guard let loaded else { preconditionFailure("The host's identity is loaded first") }
        return loaded
    }

    static var publicKey: Data { privateKey.publicKey.rawRepresentation }

    /// Proves to the relay that this host owns `hostID`, so nobody else can take
    /// its room. Derived from the private key, so it needs no storage of its own.
    static var relaySecret: Data { relaySecret(of: privateKey) }

    /// Names this host on the relay: a hash of `relaySecret`, which the relay checks
    /// the secret against. It reveals nothing about the keys.
    static var hostID: String { hostID(of: privateKey) }

    private static func relaySecret(of key: Curve25519.KeyAgreement.PrivateKey) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key.rawRepresentation),
            info: Data("atrium-relay-secret-v1".utf8),
            outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
    }

    private static func hostID(of key: Curve25519.KeyAgreement.PrivateKey) -> String {
        Data(SHA256.hash(data: relaySecret(of: key))).prefix(16).base64URLEncodedString()
    }

    /// Reads the key, making it on a Mac that has none.
    static func load() throws {
        guard loaded == nil else { return }
        // One process at a time, so the app and the host never each make one.
        let lock = FileLock(HostStorage.directory.appending(path: "identity.lock"))
        lock.wait()
        defer { lock.release() }
        loaded = try readKey()
        UserDefaults.standard.set(hostID, forKey: hostIDKey)
    }

    private static let hostIDKey = "host.id"

    /// What the app knows its host by. While the Keychain can't be read, the
    /// ID the host last had.
    static func hostIDForApp() -> String {
        do {
            try load()
            return hostID
        } catch {
            return UserDefaults.standard.string(forKey: hostIDKey) ?? "local"
        }
    }

    #if DEBUG
    /// Development builds keep their key in their own defaults, away from the
    /// Keychain. A development build is a host of its own.
    private static let debugKey = "debug.relayIdentity"
    #endif

    private static func readKey() throws -> Curve25519.KeyAgreement.PrivateKey {
        #if DEBUG
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        if let key = UserDefaults.standard.data(forKey: debugKey).flatMap({ try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: $0) }) {
            return key
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        UserDefaults.standard.set(key.rawRepresentation, forKey: debugKey)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        return key
        #else
        switch item.read() {
        case .found(let data):
            if let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) { return key }
        case .missing:
            break
        case .failed(let status):
            throw Unreadable(status: status)
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let status = item.save(key.rawRepresentation)
        guard status == errSecSuccess else { throw Unreadable(status: status) }
        return key
        #endif
    }
}
