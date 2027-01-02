import Foundation

/// Reads and manages `~/.agents` (`AGENTS.md` and `skills/`) for Settings, and
/// checks whether providers read from it via native support or symlinks. One
/// request at a time.
///
/// Reading is strictly read-only: nothing is created or modified on disk until
/// the user explicitly creates, saves, links or unlinks.
actor AgentFilesStore {
    /// What couldn't be done, as Settings shows it.
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        init(_ message: String) { self.message = message }
        init(_ action: String, _ error: any Error) { message = "Couldn’t \(action): \(error.localizedDescription)" }
    }

    private let homeDirectory: URL
    private let claudeDirectory: URL
    private var agentsDirectory: URL { homeDirectory.appending(path: ".agents", directoryHint: .isDirectory) }
    private var instructionsURL: URL { agentsDirectory.appending(path: "AGENTS.md") }
    private var skillsDirectory: URL { agentsDirectory.appending(path: "skills", directoryHint: .isDirectory) }

    init(homeDirectory: URL, claudeDirectory: URL? = nil) {
        self.homeDirectory = homeDirectory
        self.claudeDirectory = claudeDirectory ?? homeDirectory.appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// The user's own files.
    init() {
        let environment = ProcessInfo.processInfo.environment
        #if DEBUG
        if let home = environment["DIFFS_DEBUG_HOME"], !home.isEmpty {
            self.init(homeDirectory: URL(filePath: home, directoryHint: .isDirectory))
            return
        }
        #endif
        let configured = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        self.init(homeDirectory: FileManager.default.homeDirectoryForCurrentUser, claudeDirectory: configured)
    }

    func perform(_ request: AgentFilesRequest) throws -> AgentFiles {
        switch request {
        case .read: break
        case .createInstructions:
            try doing("create AGENTS.md") {
                try ensureSourceExists(for: .instructions)
                // One that's there but can't be read shows as missing.
                _ = try String(contentsOf: instructionsURL, encoding: .utf8)
            }
        case .saveInstructions(let text): try saveInstructions(text)
        case .createSkill(let name, let description): try createSkill(name: name, description: description)
        case .saveSkillFile(let skill, let relativePath, let content):
            try doing("save \(relativePath)") {
                try writeText(content, to: try file(relativePath, inSkill: skill))
            }
        case .trashSkill(let skill):
            try doing("remove \(skill)") {
                try FileManager.default.trashItem(at: try folder(ofSkill: skill), resultingItemURL: nil)
            }
        case .link(let targets): try link(targets)
        case .replace(let target, let strategy): try replace(requireLink(of: target), strategy: strategy)
        case .unlink(let target):
            let link = try requireLink(of: target)
            try doing("unlink \(link.displayProviderPath)") { try removeSymlinkIfPresent(at: link.providerURL) }
        }
        return read()
    }

    private func doing<Value>(_ action: String, _ body: () throws -> Value) throws -> Value {
        do { return try body() } catch let failure as Failure { throw failure } catch { throw Failure(action, error) }
    }

    private func read() -> AgentFiles {
        let instructions = (try? String(contentsOf: instructionsURL, encoding: .utf8)).map { text in
            AgentFiles.Instructions(
                text: text,
                modifiedAt: (try? instructionsURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            )
        }
        let links = AgentProviderDefinition.all.flatMap { provider in
            AgentFiles.LinkKind.allCases.compactMap { link(of: .init(provider: provider.info.id, kind: $0)) }
        }
        return AgentFiles(folderURL: agentsDirectory, instructions: instructions, skills: loadSkills(), links: links)
    }

    // MARK: - Editing ~/.agents

    private func saveInstructions(_ text: String) throws {
        try doing("save AGENTS.md") {
            try FileManager.default.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)
            try writeText(text, to: instructionsURL)
        }
    }

    private func createSkill(name: String, description: String) throws {
        let slug = AgentFiles.skillFolderName(for: name)
        guard !slug.isEmpty else { throw Failure("Enter a valid skill name.") }
        let folder = skillsDirectory.appending(path: slug, directoryHint: .isDirectory)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: folder.path(percentEncoded: false)) else {
            throw Failure("A skill named “\(slug)” already exists in ~/.agents/skills.")
        }

        let summary = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let descLine = summary.isEmpty ? "Describe when agents should use this skill." : summary
        let content = """
        ---
        name: \(slug)
        description: \(descLine)
        ---

        # \(slug)

        Add instructions for agents here.
        """
        try doing("create skill") {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeText(content, to: folder.appending(path: "SKILL.md"))
        }
    }

    /// A skill's own folder, never one a crafted name leads to.
    private func folder(ofSkill name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw Failure("There’s no skill named “\(name)”.") }
        return skillsDirectory.appending(path: name, directoryHint: .isDirectory)
    }

    private func file(_ relativePath: String, inSkill skill: String) throws -> URL {
        let folder = try folder(ofSkill: skill)
        guard !relativePath.split(separator: "/").contains("..") else { throw Failure("\(relativePath) isn’t part of this skill.") }
        return folder.appending(path: relativePath)
    }

    // MARK: - Linking providers

    private func link(_ targets: [AgentFiles.LinkTarget]) throws {
        var failure: (any Error)?
        for link in targets.compactMap(link(of:)) where link.status.isSafeToLink {
            do {
                try doing("link \(link.displayProviderPath)") {
                    // Only a broken one can be there.
                    try removeSymlinkIfPresent(at: link.providerURL)
                    try createSymlink(for: link)
                }
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    private func replace(_ link: AgentFiles.Link, strategy: AgentFilesRequest.ConflictStrategy) throws {
        let fm = FileManager.default
        try doing("link \(link.displayProviderPath)") {
            switch (link.status, strategy) {
            // Changed since the user was asked.
            case (.native, _), (.linked, _): return
            case (.notLinked, _), (.brokenSymlink, _): return try self.link([link.target])
            case (.existingFile, .mergeAndLink):
                try ensureSourceExists(for: link.target.kind)
                let existing = try String(contentsOf: link.providerURL, encoding: .utf8)
                let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedExisting.isEmpty {
                    let current = try String(contentsOf: instructionsURL, encoding: .utf8)
                    let trimmedCurrent = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    let merged = trimmedCurrent.isEmpty ? trimmedExisting + "\n" : trimmedCurrent + "\n\n" + trimmedExisting + "\n"
                    try writeText(merged, to: instructionsURL)
                }
                try moveToBackup(link.providerURL)

            case (.existingFolder, .mergeAndLink):
                try ensureSourceExists(for: link.target.kind)
                for entry in visibleItems(in: link.providerURL) {
                    let dest = skillsDirectory.appending(path: entry.lastPathComponent)
                    if !fm.fileExists(atPath: dest.path(percentEncoded: false)) {
                        try fm.moveItem(at: entry, to: dest)
                    }
                }
                if visibleItems(in: link.providerURL).isEmpty {
                    try fm.removeItem(at: link.providerURL)
                } else {
                    try moveToBackup(link.providerURL)
                }

            case (.existingFile, .backupAndLink), (.existingFolder, .backupAndLink), (.otherSymlink, _):
                try moveToBackup(link.providerURL)
            }
            try createSymlink(for: link)
        }
    }

    // MARK: - Filesystem inspection

    private func source(of kind: AgentFiles.LinkKind) -> URL {
        switch kind {
        case .instructions: instructionsURL
        case .skills: skillsDirectory
        }
    }

    /// Nil for what Diffs can't link, such as a target of a provider only the app knows.
    private func link(of target: AgentFiles.LinkTarget) -> AgentFiles.Link? {
        guard let definition = target.provider.definition,
              let path = target.kind == .instructions ? definition.instructionsPath : definition.skillsPath else { return nil }
        // Not as folders: a path ending in a slash is what a link leads to, not the link.
        // Claude's folder can be elsewhere.
        let url = path.hasPrefix(".claude/")
            ? claudeDirectory.appending(path: path.dropFirst(".claude/".count))
            : homeDirectory.appending(path: path)
        let source = source(of: target.kind)
        return AgentFiles.Link(
            target: target,
            providerURL: url,
            displayProviderPath: abbreviate(url),
            displaySourcePath: abbreviate(source),
            status: url.filePath == source.filePath ? .native : inspectLink(at: url, expectedTarget: source)
        )
    }

    private func requireLink(of target: AgentFiles.LinkTarget) throws -> AgentFiles.Link {
        guard let link = link(of: target) else { throw Failure("\(target.provider.name) can’t be linked to ~/.agents.") }
        return link
    }

    private func inspectLink(at url: URL, expectedTarget: URL) -> AgentFiles.LinkStatus {
        let fm = FileManager.default
        let path = url.path(percentEncoded: false)

        guard let attrs = try? fm.attributesOfItem(atPath: path) else {
            return .notLinked
        }

        if let type = attrs[.type] as? FileAttributeType, type == .typeSymbolicLink {
            let rawDest = (try? fm.destinationOfSymbolicLink(atPath: path)) ?? ""
            let resolvedDest: URL = rawDest.hasPrefix("/")
                ? URL(filePath: rawDest).standardizedFileURL.resolvingSymlinksInPath()
                : url.deletingLastPathComponent().appending(path: rawDest).standardizedFileURL.resolvingSymlinksInPath()
            let canonicalExpected = expectedTarget.standardizedFileURL.resolvingSymlinksInPath()

            if resolvedDest.path == canonicalExpected.path {
                return .linked
            }
            if !fm.fileExists(atPath: path) {
                return .brokenSymlink(destination: abbreviatePath(rawDest))
            }
            return .otherSymlink(destination: abbreviate(resolvedDest))
        }

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return .notLinked }
        if isDir.boolValue {
            let items = visibleItems(in: url)
                .map(\.lastPathComponent)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return .existingFolder(itemNames: items)
        } else {
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
            let preview = String(text.prefix(4000))
            return .existingFile(lineCount: lines, preview: preview)
        }
    }

    private func visibleItems(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    private func loadSkills() -> [AgentFiles.Skill] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: skillsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var loaded: [AgentFiles.Skill] = []
        for entry in entries {
            let resolved = entry.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolved.path(percentEncoded: false), isDirectory: &isDir),
                  isDir.boolValue else { continue }

            let skillFile = entry.appending(path: "SKILL.md")
            guard let skillText = try? String(contentsOf: skillFile, encoding: .utf8) else { continue }
            let parsed = parseFrontmatter(in: skillText, fallbackName: entry.lastPathComponent)
            let files = collectSkillFiles(in: entry, primaryContent: skillText)

            loaded.append(
                AgentFiles.Skill(
                    folderURL: entry,
                    name: parsed.name,
                    description: parsed.description,
                    files: files
                )
            )
        }

        return loaded.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func collectSkillFiles(in folder: URL, primaryContent: String) -> [AgentFiles.SkillFile] {
        var result: [AgentFiles.SkillFile] = [
            AgentFiles.SkillFile(relativePath: "SKILL.md", content: primaryContent)
        ]
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .producesRelativePathURLs]
        ) else { return result }

        var extras: [AgentFiles.SkillFile] = []
        for case let fileURL as URL in enumerator {
            guard extras.count < 12 else { break }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= 256_000 else { continue }
            let rel = fileURL.relativePath
            guard rel != "SKILL.md", let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            extras.append(AgentFiles.SkillFile(relativePath: rel, content: text))
        }
        result.append(contentsOf: extras.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending })
        return result
    }

    private func parseFrontmatter(in text: String, fallbackName: String) -> (name: String, description: String) {
        guard text.hasPrefix("---\n") else { return (fallbackName, "") }
        let frontmatter = text.dropFirst(4).components(separatedBy: "\n---").first ?? ""
        let lines = frontmatter.split(separator: "\n")

        var name = fallbackName
        var description = ""

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("name:") {
                let value = String(trimmed.dropFirst("name:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !value.isEmpty { name = value }
            } else if trimmed.hasPrefix("description:") {
                description = String(trimmed.dropFirst("description:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return (name, description)
    }

    // MARK: - Safe write / symlink helpers

    /// Resolves symlinks before writing atomically so a user's symlinked
    /// `~/.agents/AGENTS.md` (e.g. to a dotfiles repo) is never replaced.
    private func writeText(_ text: String, to url: URL) throws {
        let fm = FileManager.default
        let target: URL
        if fm.fileExists(atPath: url.path(percentEncoded: false)) {
            target = url.resolvingSymlinksInPath()
        } else {
            target = url
        }
        try Data(text.utf8).write(to: target, options: [.atomic])
    }

    private func ensureSourceExists(for kind: AgentFiles.LinkKind) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)
        switch kind {
        case .instructions:
            if !fm.fileExists(atPath: instructionsURL.path(percentEncoded: false)) {
                try writeText("# Global instructions\n\n", to: instructionsURL)
            }
        case .skills:
            try fm.createDirectory(at: skillsDirectory, withIntermediateDirectories: true)
        }
    }

    private func createSymlink(for link: AgentFiles.Link) throws {
        try ensureSourceExists(for: link.target.kind)
        let fm = FileManager.default
        try fm.createDirectory(at: link.providerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link.providerURL, withDestinationURL: source(of: link.target.kind))
    }

    private func removeSymlinkIfPresent(at url: URL) throws {
        let fm = FileManager.default
        let path = url.path(percentEncoded: false)
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeSymbolicLink else { return }
        try fm.removeItem(at: url)
    }

    private func moveToBackup(_ url: URL) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        let baseName = url.lastPathComponent
        var candidate = parent.appending(path: "\(baseName).bak")
        var counter = 2
        while fm.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = parent.appending(path: "\(baseName).bak-\(counter)")
            counter += 1
        }
        try fm.moveItem(at: url, to: candidate)
    }

    private func abbreviate(_ url: URL) -> String {
        abbreviatePath(url.filePath)
    }

    private func abbreviatePath(_ path: String) -> String {
        let normalized = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let home = homeDirectory.filePath
        if normalized == home { return "~" }
        if normalized.hasPrefix(home + "/") {
            return "~" + normalized.dropFirst(home.count)
        }
        return normalized
    }
}
