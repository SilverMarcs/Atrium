import Foundation

nonisolated struct AgentUsageSnapshot: Codable, Sendable {
    var status: String
    var plan: String?
    var windows: [AgentUsageWindow] = []
    var usageMessage: String? = "Unavailable"
}
