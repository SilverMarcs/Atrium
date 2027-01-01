import Foundation
import Security
import SwiftDictation

extension DictationSettings {
    /// Dictation settings with the key kept where Diffs has always kept it.
    static func diffs() -> DictationSettings {
        DictationSettings(keyStore: DiffsDictationKeyStore())
    }
}

/// Release builds keep each key in the data protection keychain through
/// `KeychainItem`, which also moves a Mac key from the login keychain.
/// Development builds keep it in their own defaults, away from the Keychain.
nonisolated struct DiffsDictationKeyStore: DictationKeyStore {
    #if DEBUG
    private static let debugKey = "debug.dictationAPIKey"

    private func debugKey(for provider: TranscriptionProvider) -> String {
        provider == .openAI ? Self.debugKey : "\(Self.debugKey).\(provider.rawValue)"
    }

    func key(for provider: TranscriptionProvider) async -> String {
        UserDefaults.standard.string(forKey: debugKey(for: provider)) ?? ""
    }

    func setKey(_ key: String, for provider: TranscriptionProvider) async throws {
        UserDefaults.standard.set(key.isEmpty ? nil : key, forKey: debugKey(for: provider))
    }
    #else
    private func item(for provider: TranscriptionProvider) -> KeychainItem {
        KeychainItem(
            service: KeychainItem.service("dictation"),
            account: KeychainDictationKeyStore.account(for: provider),
            accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        )
    }

    @concurrent
    func key(for provider: TranscriptionProvider) async -> String {
        guard case .found(let data) = item(for: provider).read() else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @concurrent
    func setKey(_ key: String, for provider: TranscriptionProvider) async throws {
        let item = item(for: provider)
        let status = key.isEmpty ? item.delete() : item.save(Data(key.utf8))
        guard status == errSecSuccess else {
            throw DictationError("Couldn’t save the API key in Keychain (\(status)).")
        }
    }
    #endif
}
