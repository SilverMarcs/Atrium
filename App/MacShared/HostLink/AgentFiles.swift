import Foundation

/// `~/.agents` as the host finds it, with `AGENTS.md` and `skills/`, and
/// whether each provider reads from it. The host reads and changes the files;
/// Settings shows them.
nonisolated struct AgentFiles: Codable, Sendable, Equatable {
    struct Instructions: Codable, Sendable, Equatable {
        let text: String
        let modifiedAt: Date?
    }

    struct SkillFile: Codable, Sendable, Identifiable, Equatable {
        let relativePath: String
        let content: String

        var id: String { relativePath }
    }

    struct Skill: Codable, Sendable, Identifiable, Equatable {
        let folderURL: URL
        let name: String
        let description: String
        /// `SKILL.md` first.
        let files: [SkillFile]

        var folderName: String { folderURL.lastPathComponent }
        var id: String { folderName }
    }

    enum LinkKind: String, Codable, Sendable, CaseIterable {
        case instructions = "Instructions"
        case skills = "Skills"
    }

    /// A place a provider reads from, which can be linked to `~/.agents`.
    struct LinkTarget: Codable, Sendable, Hashable {
        let provider: AgentProvider
        let kind: LinkKind
    }

    enum LinkStatus: Codable, Sendable, Equatable {
        /// The provider reads `~/.agents/…` directly without a symlink.
        case native
        /// Symlinked directly to `~/.agents/…`.
        case linked
        /// Nothing exists at the provider's path yet.
        case notLinked
        /// A regular file already exists at the provider's path.
        case existingFile(lineCount: Int, preview: String)
        /// A regular directory already exists at the provider's path.
        case existingFolder(itemNames: [String])
        /// A symlink already exists here, pointing somewhere other than `~/.agents`.
        case otherSymlink(destination: String)
        /// A dangling symlink exists here.
        case brokenSymlink(destination: String)

        var isReady: Bool {
            switch self {
            case .native, .linked: true
            default: false
            }
        }

        /// Linking replaces nothing of the user's.
        var isSafeToLink: Bool {
            switch self {
            case .notLinked, .brokenSymlink: true
            default: false
            }
        }
    }

    struct Link: Codable, Sendable, Identifiable, Equatable {
        let target: LinkTarget
        let providerURL: URL
        let displayProviderPath: String
        let displaySourcePath: String
        let status: LinkStatus

        var id: LinkTarget { target }

        var symlinkCommand: String {
            "ln -s \(displaySourcePath) \(displayProviderPath)"
        }
    }

    /// `~/.agents`, there or not.
    let folderURL: URL
    let instructions: Instructions?
    let skills: [Skill]
    /// Of every provider the host knows, installed or not.
    let links: [Link]

    var instructionsURL: URL { folderURL.appending(path: "AGENTS.md") }

    /// The `~/.agents/skills` folder name a new skill called `raw` gets.
    static func skillFolderName(for raw: String) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

extension AgentFiles {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        folderURL = try container.decode(URL.self, forKey: .folderURL)
        instructions = try container.decodeIfPresent(Instructions.self, forKey: .instructions)
        skills = try container.decode([Skill].self, forKey: .skills)
        // A newer host may have links of a kind this app doesn't know.
        links = try container.decode(LossyRows<Link>.self, forKey: .links).values
    }
}

/// Each replies with the files as they are then.
nonisolated enum AgentFilesRequest: Codable, Sendable {
    /// What to do with what's at a provider's path when linking it.
    enum ConflictStrategy: String, Codable, Sendable {
        case mergeAndLink
        case backupAndLink
    }

    case read
    /// Creates `AGENTS.md`, leaving one that's there as it is.
    case createInstructions
    /// Replaces the text of `AGENTS.md`.
    case saveInstructions(String)
    case createSkill(name: String, description: String)
    case saveSkillFile(skill: String, relativePath: String, content: String)
    case trashSkill(String)
    /// Links those that nothing of the user's is in the way of.
    case link([AgentFiles.LinkTarget])
    case replace(AgentFiles.LinkTarget, ConflictStrategy)
    case unlink(AgentFiles.LinkTarget)
}
