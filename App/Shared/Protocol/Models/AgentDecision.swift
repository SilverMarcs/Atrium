import Foundation

nonisolated enum AgentDecision: Codable, Sendable, Hashable {
    struct Draft: Codable, Sendable, Hashable {
        var selectedOptionValues: [String]
        var customAnswer: String?
    }

    case approval(decision: ProviderApprovalDecision)
    case answers(values: [String: Draft])
    case dismiss
}
