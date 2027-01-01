import Foundation
import Security

/// One secret in the data protection keychain. Its items belong to the app's
/// identifier, not to one signed copy of it, so no build ever asks for access.
/// On the Mac, a secret still in the login keychain from an earlier version
/// moves over the first time it's read. Nothing here can show a dialog, so it's
/// safe on any thread; work that nothing waits on reads in the background.
nonisolated struct KeychainItem: Sendable {
    enum Lookup: Sendable {
        case found(Data)
        case missing
        /// The keychain couldn't answer; whatever is stored there may still exist.
        case failed(OSStatus)
    }

    let service: String
    let account: String
    var accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    /// Names a service after the app, also from one of its extensions. A Mac
    /// build signed for development, such as a local Release build, has
    /// services of its own, so it never shares secrets, or the host identity,
    /// with the installed app.
    static func service(_ name: String) -> String {
        var service = appBundleIdentifier + "." + name
        #if os(macOS)
        if isDevelopmentSigned { service += ".local" }
        #endif
        return service
    }

    /// An extension's identifier extends its app's.
    private static var appBundleIdentifier: String {
        let identifier = Bundle.main.bundleIdentifier ?? "com.SilverMarcs.Atrium"
        guard Bundle.main.bundleURL.pathExtension == "appex" else { return identifier }
        return identifier.split(separator: ".").dropLast().joined(separator: ".")
    }

    func read() -> Lookup {
        switch copyData(query(dataProtection: true)) {
        case .missing:
            #if os(macOS)
            return moveLegacyItem()
            #else
            return .missing
            #endif
        case let lookup:
            return lookup
        }
    }

    @discardableResult
    func save(_ data: Data) -> OSStatus {
        var item = query(dataProtection: true)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        item[kSecAttrAccessible as String] = accessibility
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil)
    }

    @discardableResult
    func delete() -> OSStatus {
        let status = SecItemDelete(query(dataProtection: true) as CFDictionary)
        #if os(macOS)
        // Otherwise the next read would move the old copy back.
        _ = Self.preventLegacyPrompts
        SecItemDelete(query(dataProtection: false) as CFDictionary)
        #endif
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    /// On the Mac, `false` limits a query to the login keychain; without the
    /// key, a query would match items in both keychains.
    private func query(dataProtection: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: dataProtection,
        ]
    }

    private func copyData(_ query: [String: Any]) -> Lookup {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data { return .found(data) }
        return status == errSecItemNotFound ? .missing : .failed(status)
    }

    #if os(macOS)
    /// Copies the login keychain's item into the data protection keychain and
    /// removes the old one. The installed app passes the old item's access list
    /// silently; any other copy is refused at once instead of asking.
    private func moveLegacyItem() -> Lookup {
        _ = Self.preventLegacyPrompts
        let lookup = copyData(query(dataProtection: false))
        if case .found(let data) = lookup, save(data) == errSecSuccess {
            SecItemDelete(query(dataProtection: false) as CFDictionary)
        }
        return lookup
    }

    /// Whether the login keychain is unlocked and holds an item of this
    /// service, such as another tool's credentials, checked without any prompt.
    static func loginKeychainCanRead(service: String) -> Bool {
        _ = preventLegacyPrompts
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: false,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Login keychain calls fail instead of showing a password or "allow access"
    /// dialog, which would block the calling thread until someone answers. This
    /// covers the whole process; nothing in the app needs those dialogs. It's
    /// deprecated, but `kSecUseAuthenticationUIFail` doesn't stop these dialogs.
    private static let preventLegacyPrompts: Void = {
        SecKeychainSetUserInteractionAllowed(false)
    }()

    /// Whether a development certificate signed this copy, as it does every
    /// local build; releases carry a Developer ID signature.
    private static let isDevelopmentSigned: Bool = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let certificates = (information as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first,
              let name = SecCertificateCopySubjectSummary(leaf) as String? else { return false }
        return name.hasPrefix("Apple Development:") || name.hasPrefix("Mac Developer:")
    }()
    #endif
}
