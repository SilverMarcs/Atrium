import Foundation
#if os(iOS)
import UIKit
#else
import SystemConfiguration
#endif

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

extension PairedHost {
    /// Native registration metadata, including this pairing’s push routing label.
    @MainActor var clientMetadata: [String: String] {
        #if os(iOS)
        let name = PushSubscriptions.shared.clientLabel(UIDevice.current.name, host: self)
        return ["label": "Diffs " + name, "deviceType": "mobile"]
        #else
        let name = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        return ["label": "Diffs " + name, "deviceType": "desktop"]
        #endif
    }
}
