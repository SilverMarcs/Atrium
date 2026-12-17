import Foundation

nonisolated extension AgentProvider: Identifiable {
    var id: String { instanceId }
}

nonisolated extension WireProvider: Identifiable {
    var id: String { provider.id }
}

nonisolated extension SnoozePreset {
    var title: String { label.isEmpty ? whenLabel : "\(label) · \(whenLabel)" }
}
