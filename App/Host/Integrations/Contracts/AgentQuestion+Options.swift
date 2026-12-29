import Foundation

extension AgentQuestion {
    /// What each option of a provider's question says about itself, keyed by its label.
    nonisolated static func optionDescriptions(_ options: [[String: Any]]) -> [String: String] {
        Dictionary(options.compactMap { option in
            guard let label = option["label"] as? String else { return nil }
            return (label, option["description"] as? String ?? "")
        }, uniquingKeysWith: { _, new in new })
    }
}
