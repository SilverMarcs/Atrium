import Foundation

/// The ID of an agent provider, which task IDs start with, so it never has a
/// colon. A host can have providers this build has never heard of: what one
/// is called and looks like comes from its host, in `AgentProviderInfo`.
nonisolated struct AgentProvider: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }

    static let codex = Self(rawValue: "codex")
    static let claude = Self(rawValue: "claude")
    static let antigravity = Self(rawValue: "antigravity")
    static let grok = Self(rawValue: "grok")

    var id: String { rawValue }
}
