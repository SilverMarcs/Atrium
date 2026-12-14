import Foundation
import Security

@MainActor
@Observable
final class DictationSettings {
    private(set) var apiKey = ""
    var error: String?
    var isEnabled: Bool { !apiKey.isEmpty }

    private let item = KeychainItem(
        service: KeychainItem.service("dictation"),
        account: "openai-api-key",
        accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    )

    init() {
        #if DEBUG
        apiKey = UserDefaults.standard.string(forKey: Self.debugKey) ?? ""
        #else
        if case .found(let data) = item.read() {
            apiKey = String(decoding: data, as: UTF8.self)
        }
        #endif
    }

    #if DEBUG
    /// Development builds keep the key in their own defaults, away from the Keychain.
    private static let debugKey = "debug.dictationAPIKey"
    #endif

    func save(_ value: String) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        UserDefaults.standard.set(key.isEmpty ? nil : key, forKey: Self.debugKey)
        #else
        let status = key.isEmpty ? item.delete() : item.save(Data(key.utf8))
        guard status == errSecSuccess else {
            error = "Couldn’t save the API key in Keychain (\(status))."
            return
        }
        #endif
        apiKey = key
        error = nil
    }
}
