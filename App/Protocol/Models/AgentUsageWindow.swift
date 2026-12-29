import Foundation

nonisolated struct AgentUsageWindow: Codable, Sendable, Identifiable {
    enum Limit: Codable, Sendable, Equatable {
        case fiveHour
        case weekly
        case weeklyModel(String)
        case other(String)
    }

    let id: String
    let limit: Limit
    let usedPercent: Double
    var resetsAt: Date?

    var title: String {
        switch limit {
        case .fiveHour: "5-hour usage"
        case .weekly: "Weekly usage"
        case .weeklyModel(let model): "Weekly \(model) usage"
        case .other(let title): title
        }
    }

    var percent: String {
        (usedPercent / 100).formatted(.percent.precision(.fractionLength(0)))
    }
}
