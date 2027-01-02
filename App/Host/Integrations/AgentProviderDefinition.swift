import Foundation

/// A provider this host has. Adding one takes its definition here, its
/// adapter in `HostServer` and its updates in `AgentCLIInstallation`. Clients need no change: they learn its name, icon,
/// models and tasks from the host. Give it an `AgentProviderInfo` of its own,
/// with an icon, as clients already released have no symbol for it.
nonisolated struct AgentProviderDefinition: Sendable {
    let info: AgentProviderInfo
    /// The command that runs its CLI.
    let command: String
    /// What its processes are called, besides its command.
    var otherProcessNames: [String] = []
    /// Its server runs as the host's child, so stopping the host ends its turns.
    var endsWithHost = false
    /// Where it reads the user's own instructions and skills, from the home
    /// folder, for Settings to link to `~/.agents`. Nil when it can't be linked.
    var instructionsPath: String?
    var skillsPath: String?

    /// In the order clients list them, which `HostServer` keeps its adapters in.
    static let all = [
        Self(info: .known(.codex), command: "codex", instructionsPath: ".codex/AGENTS.md", skillsPath: ".agents/skills"),
        Self(info: .known(.claude), command: "claude", instructionsPath: ".claude/CLAUDE.md", skillsPath: ".claude/skills"),
        Self(info: .known(.antigravity), command: "agy", otherProcessNames: ["antigravity"], endsWithHost: true,
             instructionsPath: ".gemini/GEMINI.md", skillsPath: ".gemini/config/skills"),
        // Grok loads every Markdown file in its rules folder, in every project.
        Self(info: .known(.grok), command: "grok", otherProcessNames: ["agent-host"], endsWithHost: true,
             instructionsPath: ".grok/rules/AGENTS.md", skillsPath: ".grok/skills"),
    ]

    static let processNames = Set(all.flatMap { [$0.command] + $0.otherProcessNames })
}

nonisolated extension AgentProvider {
    /// Nil for a provider this host doesn't have, such as one a newer host kept tasks of.
    var definition: AgentProviderDefinition? { AgentProviderDefinition.all.first { $0.info.id == self } }
    var info: AgentProviderInfo { definition?.info ?? .known(self) }
    var name: String { info.name }
    var command: String { definition?.command ?? rawValue }
}
