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
