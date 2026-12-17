import Foundation

nonisolated struct PairedHost: Codable, Hashable, Identifiable, Sendable {
    let hostID: String
    let origin: URL
    let pushKey: String?
    let pushNonce: UUID
    let hostName: String
    let hostIcon: HostIcon
    var id: String { hostID }

    init(link: PairingLink) {
        hostID = link.hostID
        origin = link.origin
        pushKey = link.pushKey
        pushNonce = UUID()
        hostName = link.hostName
        hostIcon = link.hostIcon
    }
}
