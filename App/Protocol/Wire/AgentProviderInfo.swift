import Foundation

/// What clients show a provider as and how they treat it. The host describes
/// each of its providers, so a client shows one that's newer than itself.
nonisolated struct AgentProviderInfo: Codable, Sendable, Hashable, Identifiable {
    struct Tint: Codable, Sendable, Hashable {
        var red: Double
        var green: Double
        var blue: Double
    }

    var id: AgentProvider
    var name: String
    /// The color of its icon. Nil for one in the text's color.
    var tint: Tint?
    /// A PNG at least 96 pixels tall whose opacity is the icon's shape. It
    /// comes with the provider list, so keep it to a few kilobytes. Clients
    /// have the symbols of the providers in `known(_:)` and need none.
    var icon: Data?
    /// Where its website says how to install it.
    var installationGuide: URL?
    /// Whether a new permission mode only shows once the provider confirms it.
    var confirmsPermissionMode = false

    /// What this build knows of a provider by itself: all there is from a host
    /// that doesn't describe its providers. One it has never heard of is named for its ID.
    static func known(_ provider: AgentProvider) -> Self {
        switch provider {
        case .codex:
            Self(id: provider, name: "Codex", tint: Tint(red: 0.0, green: 0.58, blue: 0.48),
                 installationGuide: URL(string: "https://developers.openai.com/codex/cli"))
        case .claude:
            Self(id: provider, name: "Claude", tint: Tint(red: 0.84, green: 0.41, blue: 0.23),
                 installationGuide: URL(string: "https://docs.claude.com/en/docs/claude-code/setup"), confirmsPermissionMode: true)
        case .antigravity:
            Self(id: provider, name: "Antigravity", tint: Tint(red: 0.26, green: 0.52, blue: 0.96),
                 installationGuide: URL(string: "https://antigravity.google/product/antigravity-cli"))
        case .grok:
            Self(id: provider, name: "Grok Build", installationGuide: URL(string: "https://docs.grok.com/build/overview"))
        default:
            Self(id: provider, name: provider.rawValue.split(whereSeparator: { "-_ ".contains($0) })
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " "))
        }
    }
}

extension AgentProviderInfo {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let known = Self.known(try container.decode(AgentProvider.self, forKey: .id))
        id = known.id
        let name = container.lenient(.name, or: "")
        self.name = name.isEmpty ? known.name : name
        tint = container.lenient(.tint, or: known.tint)
        icon = container.lenient(.icon, or: nil)
        installationGuide = container.lenient(.installationGuide, or: known.installationGuide)
        confirmsPermissionMode = container.lenient(.confirmsPermissionMode, or: known.confirmsPermissionMode)
    }
}
