import Foundation

/// Checks what Settings does with `~/.agents` and its links, in a home folder of its own.
@main @MainActor
struct AgentFilesTests {
    static let fm = FileManager.default
    static let home = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory).standardizedFileURL
    static let store = AgentFilesStore(homeDirectory: home)

    static func main() async throws {
        try? fm.removeItem(at: home)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)

        var files = try await store.perform(.read)
        check(files.instructions == nil && files.skills.isEmpty, "an empty home has nothing")
        check(try fm.contentsOfDirectory(atPath: home.path).isEmpty, "reading creates nothing")
        check(status(files, .codex, .skills) == .native && status(files, .claude, .skills) == .notLinked, "links as found")

        // Instructions, and a file elsewhere they're a link to.
        try write("old", "dotfiles/AGENTS.md")
        try fm.createDirectory(at: url(".agents"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url(".agents/AGENTS.md"), withDestinationURL: url("dotfiles/AGENTS.md"))
        files = try await store.perform(.saveInstructions("# Rules\n"))
        check(files.instructions?.text == "# Rules\n" && text("dotfiles/AGENTS.md") == "# Rules\n", "saves where the link goes")
        check(isLink(".agents/AGENTS.md"), "the link stays")
        files = try await store.perform(.createInstructions)
        check(files.instructions?.text == "# Rules\n", "creating leaves what's there")

        // Skills.
        files = try await store.perform(.createSkill(name: "Swift Testing", description: ""))
        check(files.skills.map(\.folderName) == ["swift-testing"], "creates a skill")
        await fails("already exists") { try await store.perform(.createSkill(name: "swift testing", description: "")) }
        await fails("valid skill name") { try await store.perform(.createSkill(name: "!!", description: "")) }
        try write("echo 1", ".agents/skills/swift-testing/scripts/run.sh")
        try write("---\nname: Linked\ndescription: \"One\"\n---\n", "dotfiles/linked/SKILL.md")
        try fm.createSymbolicLink(at: url(".agents/skills/linked"), withDestinationURL: url("dotfiles/linked"))
        files = try await store.perform(.saveSkillFile(skill: "swift-testing", relativePath: "scripts/run.sh", content: "echo 2"))
        check(text(".agents/skills/swift-testing/scripts/run.sh") == "echo 2", "saves a file in a skill's folder")
        check(!fm.fileExists(atPath: url(".agents/skills/swift-testing/run.sh").path), "and nowhere else")
        let linked = files.skills.first { $0.folderName == "linked" }
        check(linked?.name == "Linked" && linked?.description == "One", "reads a skill's name and description")
        _ = try await store.perform(.saveSkillFile(skill: "linked", relativePath: "SKILL.md", content: "b"))
        check(text("dotfiles/linked/SKILL.md") == "b", "saves in a skill that's a link")
        await fails("isn’t part") { try await store.perform(.saveSkillFile(skill: "linked", relativePath: "../../AGENTS.md", content: "")) }
        await fails("no skill") { try await store.perform(.saveSkillFile(skill: "..", relativePath: "AGENTS.md", content: "")) }
        await fails("no skill") { try await store.perform(.trashSkill("..")) }

        // Links with nothing in the way.
        try write("theirs", ".claude/CLAUDE.md")
        try fm.createDirectory(at: url(".gemini"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url(".gemini/GEMINI.md"), withDestinationURL: url("gone"))
        files = try await store.perform(.link(files.links.map(\.target)))
        check(status(files, .codex, .instructions) == .linked && status(files, .antigravity, .instructions) == .linked, "links and repairs")
        check(status(files, .claude, .skills) == .linked && status(files, .antigravity, .skills) == .linked, "links skills")
        check(status(files, .claude, .instructions) == .existingFile(lineCount: 1, preview: "theirs"), "leaves what's in the way")
        files = try await store.perform(.unlink(target(.antigravity, .instructions)))
        check(status(files, .antigravity, .instructions) == .notLinked && text("dotfiles/AGENTS.md") == "# Rules\n", "unlinks only the link")
        files = try await store.perform(.unlink(target(.claude, .instructions)))
        check(text(".claude/CLAUDE.md") == "theirs", "never removes a file as a link")

        // What's in the way.
        try write("before", ".claude/CLAUDE.md.bak")
        files = try await store.perform(.replace(target(.claude, .instructions), .mergeAndLink))
        check(files.instructions?.text == "# Rules\n\ntheirs\n" && status(files, .claude, .instructions) == .linked, "merges instructions")
        check(text(".claude/CLAUDE.md.bak") == "before" && text(".claude/CLAUDE.md.bak-2") == "theirs", "keeps every backup")
        files = try await store.perform(.replace(target(.claude, .instructions), .mergeAndLink))
        check(files.instructions?.text == "# Rules\n\ntheirs\n", "one linked meanwhile stays as it is")

        try fm.removeItem(at: url(".claude/skills"))
        try write("---\nname: own\n---\n", ".claude/skills/own/SKILL.md")
        try write("clash", ".claude/skills/linked/SKILL.md")
        files = try await store.perform(.replace(target(.claude, .skills), .mergeAndLink))
        check(files.skills.contains { $0.name == "own" } && status(files, .claude, .skills) == .linked, "moves skills over")
        check(text(".claude/skills.bak/linked/SKILL.md") == "clash" && text("dotfiles/linked/SKILL.md") == "b", "backs up one that's there already")

        try fm.removeItem(at: url(".codex/AGENTS.md"))
        try fm.createSymbolicLink(at: url(".codex/AGENTS.md"), withDestinationURL: url("dotfiles/linked/SKILL.md"))
        files = try await store.perform(.read)
        check(status(files, .codex, .instructions) == .otherSymlink(destination: "~/dotfiles/linked/SKILL.md"), "finds another link")
        files = try await store.perform(.replace(target(.codex, .instructions), .backupAndLink))
        check(status(files, .codex, .instructions) == .linked && isLink(".codex/AGENTS.md.bak"), "backs another link up")

        // Instructions that can't be read are never written over.
        try Data([0xFF, 0xFE, 0xFF]).write(to: url("dotfiles/AGENTS.md"))
        try write("more", ".gemini/GEMINI.md")
        await fails("Couldn’t link") { try await store.perform(.replace(target(.antigravity, .instructions), .mergeAndLink)) }
        await fails("Couldn’t create") { try await store.perform(.createInstructions) }
        check(try Data(contentsOf: url("dotfiles/AGENTS.md")).count == 3 && text(".gemini/GEMINI.md") == "more", "keeps both files")

        // Over the link, from a host with a provider this app has never heard of.
        let encoder = PropertyListEncoder(), decoder = PropertyListDecoder()
        check(try decoder.decode(AgentFiles.self, from: encoder.encode(files)) == files, "survives the link")
        let newer = String(decoding: try JSONEncoder().encode(files), as: UTF8.self).replacingOccurrences(of: "\"provider\":\"claude\"", with: "\"provider\":\"new\"")
        check(try JSONDecoder().decode(AgentFiles.self, from: Data(newer.utf8)).links.count { $0.target.provider.rawValue == "new" } == 2, "keeps the links of a provider it doesn't know")
        check(!files.links.contains { $0.target.provider.rawValue == "new" }, "lists only its own providers' links")
        await fails("can’t be linked") { try await store.perform(.replace(target(AgentProvider(rawValue: "new"), .skills), .backupAndLink)) }
        print("Agent files tests passed")
    }

    static func url(_ path: String) -> URL { home.appending(path: path) }
    static func text(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
    static func isLink(_ path: String) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: url(path).path)) != nil }
    static func target(_ provider: AgentProvider, _ kind: AgentFiles.LinkKind) -> AgentFiles.LinkTarget { .init(provider: provider, kind: kind) }
    static func status(_ files: AgentFiles, _ provider: AgentProvider, _ kind: AgentFiles.LinkKind) -> AgentFiles.LinkStatus? {
        files.links.first { $0.target == target(provider, kind) }?.status
    }

    static func write(_ text: String, _ path: String) throws {
        try fm.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url(path))
    }

    static func fails(_ message: String, _ body: () async throws -> AgentFiles) async {
        do {
            _ = try await body()
            check(false, "should fail: \(message)")
        } catch {
            check(error.localizedDescription.contains(message), "\(error.localizedDescription) says \(message)")
        }
    }

    static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) {
        guard (try? condition()) == true else {
            print("FAILED: \(message)")
            exit(1)
        }
    }
}
