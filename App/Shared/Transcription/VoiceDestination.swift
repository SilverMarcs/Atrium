import Foundation

/// T3's voice grant destination. Device audio never goes through a host.
nonisolated struct VoiceDestination: Codable, Hashable {
    enum Kind: String, Codable { case device, environment, cloud }
    let kind: Kind
    var environmentId: String?
    var provider: String?
    var model: String?
}

nonisolated struct VoiceOption: Codable, Hashable {
    let label: String
    let destination: VoiceDestination
}

/// Companion choices are scoped to the paired environment. The local Mac
/// uses the voice grant from its T3 settings window.
extension HostClient {
    private var voiceKey: String { "voice.destination." + id }

    var voiceDestination: VoiceDestination? {
        get {
            if let data = UserDefaults.standard.data(forKey: voiceKey) {
                return try? JSONDecoder().decode(VoiceDestination.self, from: data)
            }
            return AppleSpeechEngine.isAvailable ? VoiceDestination(kind: .device) : nil
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: voiceKey)
        }
    }

    func voiceOptions() async throws -> [VoiceOption] {
        guard case .voiceOptions(let choices) = try await request(.voiceOptions)
        else { throw HostClientError.unexpectedReply }
        return choices
    }
}
