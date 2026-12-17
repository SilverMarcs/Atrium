import Foundation
import Security

/// One secret in the data protection keychain.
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

    /// Names a service after the app. A Mac build signed for development, such
    /// as a local Release build, has services of its own, so it never shares
    /// secrets, or the host identity, with the installed app.
    static func service(_ name: String) -> String {
        var service = (Bundle.main.bundleIdentifier ?? "com.SilverMarcs.Atrium") + "." + name
        #if os(macOS)
        if isDevelopmentSigned { service += ".local" }
        #endif
        return service
    }

    func read() -> Lookup {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data { return .found(data) }
        return status == errSecItemNotFound ? .missing : .failed(status)
    }

    @discardableResult
    func save(_ data: Data) -> OSStatus {
        var item = query
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        item[kSecAttrAccessible as String] = accessibility
        item[kSecValueData as String] = data
        return SecItemAdd(item as CFDictionary, nil)
    }

    @discardableResult
    func delete() -> OSStatus {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecItemNotFound ? errSecSuccess : status
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    #if os(macOS)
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
