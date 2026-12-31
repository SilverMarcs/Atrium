import Foundation
import Security

@MainActor
@Observable
final class DictationSettings {
    private(set) var apiKey = ""
    var error: String?
    var isEnabled: Bool { !apiKey.isEmpty }
    /// A key saved before the stored one finished loading is newer.
    @ObservationIgnored private var hasSaved = false

    private nonisolated static let item = KeychainItem(
        service: KeychainItem.service("dictation"),
        account: "openai-api-key",
        accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
    )

    /// Reads the key in the background, so launch never waits on the keychain.
    init() {
        #if DEBUG
        apiKey = UserDefaults.standard.string(forKey: Self.debugKey) ?? ""
        #else
        Task { [weak self] in
            let key = await Self.loadKey()
            if let self, !self.hasSaved { self.apiKey = key }
        }
        #endif
    }

    @concurrent
    private nonisolated static func loadKey() async -> String {
        guard case .found(let data) = item.read() else { return "" }
        return String(decoding: data, as: UTF8.self)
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
        hasSaved = true
        let status = key.isEmpty ? Self.item.delete() : Self.item.save(Data(key.utf8))
        guard status == errSecSuccess else {
            error = "Couldn’t save the API key in Keychain (\(status))."
            return
        }
        #endif
        apiKey = key
        error = nil
    }
}
