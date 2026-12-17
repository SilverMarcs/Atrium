import SwiftUI

@Observable
final class Workspace: Identifiable, Hashable, Codable {
    var id: UUID
    var name: String

    /// The primary folder: agents start here and commands run here.
    private(set) var directory: String
    /// The project's other folders, anywhere on the host. Each one that's a
    /// repository's top folder gets Source Control; the rest show files only.
    private(set) var additionalFolders: [String] = []
    var projectTypeRaw: String
    /// Drafts put aside, newest first.
    private(set) var scratchpad: [ScratchpadEntry] = []
    private(set) var customIconFilename: String?

    private(set) var commands: [Command]
    private(set) var primaryScriptID: UUID?
    @ObservationIgnored private var pendingPrimary: UUID?
    @ObservationIgnored private var importingScripts: Task<HostReply, Never>?
    @ObservationIgnored private var lastScripts: [WireProjectScript]?

    @ObservationIgnored
    weak var store: WorkspaceStore?

    var url: URL {
        URL(fileURLWithPath: directory)
    }

    /// Every folder of the project, the primary one first.
    var folders: [String] { [directory] + additionalFolders }

    /// T3's ref list omits the main checkout identity for projects opened
    /// directly on a linked worktree. Resolve that once per folder set.
    @ObservationIgnored private var checkoutCache: (folders: [String], paths: [String: String])?
    var mainCheckouts: [String: String] {
        let paths = folders
        if let checkoutCache, checkoutCache.folders == paths { return checkoutCache.paths }
        var roots: [String: String] = [:]
        for path in paths {
            if let checkout = GitCheckout(rootedAt: URL(filePath: path)), checkout.linkedWorktreeURL != nil {
                roots[path] = checkout.mainCheckoutURL.filePath
            }
        }
        checkoutCache = (paths, roots)
        return roots
    }

    /// What clients may reach through the project.
    var access: WorkspaceAccess { WorkspaceAccess(folders: folders) }

    /// Replaces the project's folders, the first becoming the primary one.
    func setFolders(_ folders: [String]) {
        guard let primary = folders.first else { return }
        directory = primary
        additionalFolders = Array(folders.dropFirst())
        store?.scheduleSave()
    }

    var projectType: ProjectType {
        get { ProjectType(rawValue: projectTypeRaw) ?? .unknown }
        set { projectTypeRaw = newValue.rawValue }
    }

    func detectProjectType() {
        projectType = ProjectType.detect(at: url)
    }

    // MARK: - Custom Icon

    static func iconsDirectory() -> URL {
        let dir = HostStorage.directory.appending(path: "TaskWorkspace/WorkspaceIcons", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var customIconURL: URL? {
        guard let name = customIconFilename, !name.isEmpty else { return nil }
        return Self.iconsDirectory().appendingPathComponent(name)
    }

    func setCustomIcon(from sourceURL: URL) throws {
        let fm = FileManager.default
        let dir = Self.iconsDirectory()
        let allowed: Set<String> = ["icns", "png", "jpg", "jpeg"]
        let ext = sourceURL.pathExtension.lowercased()
        let safeExt = allowed.contains(ext) ? ext : "png"
        // A new URL refreshes image views even when replacing an image of the same type.
        let filename = "\(id.uuidString)-\(UUID().uuidString).\(safeExt)"
        let dest = dir.appending(path: filename)
        try fm.copyItem(at: sourceURL, to: dest)
        let prior = customIconFilename
        customIconFilename = filename
        if let prior {
            try? fm.removeItem(at: dir.appending(path: prior))
        }
        store?.scheduleSave()
    }

    func clearCustomIcon() {
        if let name = customIconFilename {
            let url = Self.iconsDirectory().appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
        }
        customIconFilename = nil
        store?.scheduleSave()
    }

    init(name: String, folders: [String]) {
        self.id = UUID()
        self.name = name
        self.directory = folders.first ?? ""
        self.additionalFolders = Array(folders.dropFirst())
        self.projectTypeRaw = ProjectType.unknown.rawValue
        self.commands = []
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case id, name, directory, additionalFolders, projectTypeRaw, scratchpad
        case customIconFilename
        case commands, pendingPrimary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.directory = try c.decode(String.self, forKey: .directory)
        self.additionalFolders = try c.decodeIfPresent([String].self, forKey: .additionalFolders) ?? []
        self.projectTypeRaw = try c.decode(String.self, forKey: .projectTypeRaw)
        self.scratchpad = try c.decode([ScratchpadEntry].self, forKey: .scratchpad)
        self.customIconFilename = try c.decodeIfPresent(String.self, forKey: .customIconFilename)
        let saved = try c.decodeIfPresent([Command].self, forKey: .commands) ?? []
        self.pendingPrimary = try c.decodeIfPresent(UUID.self, forKey: .pendingPrimary) ?? saved.first { $0.wasDefault }?.id
        self.commands = saved.filter { !$0.isProjectScript }
        for cmd in commands { cmd.workspace = self }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(directory, forKey: .directory)
        try c.encode(additionalFolders, forKey: .additionalFolders)
        try c.encode(projectTypeRaw, forKey: .projectTypeRaw)
        try c.encode(scratchpad, forKey: .scratchpad)
        try c.encodeIfPresent(customIconFilename, forKey: .customIconFilename)
        try c.encodeIfPresent(pendingPrimary, forKey: .pendingPrimary)
        try c.encode(commands.filter { !$0.isProjectScript }, forKey: .commands)
    }

    // MARK: - Scratchpad

    /// The drafts for clients, which fetch their images by file name.
    var scratchpadDrafts: [ScratchpadDraft] {
        scratchpad.map { ScratchpadDraft(id: $0.id, text: $0.text, imageKeys: $0.imageFiles) }
    }

    func addToScratchpad(_ text: String, images: [Data]) throws {
        scratchpad.insert(ScratchpadEntry(text: text, imageFiles: try ScratchpadEntry.save(images)), at: 0)
    }

    func editScratchpadDraft(_ id: UUID, text: String) {
        guard let index = scratchpad.firstIndex(where: { $0.id == id }) else { return }
        scratchpad[index].text = text
    }

    /// Removes a draft, deleting its image files.
    /// - Returns: Its text and images as they were added.
    func removeScratchpadDraft(_ id: UUID) -> (text: String, images: [Data])? {
        guard let index = scratchpad.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = scratchpad.remove(at: index)
        defer { entry.deleteImages() }
        return (entry.text, entry.images())
    }

    // MARK: - Hashable

    static func == (lhs: Workspace, rhs: Workspace) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    // MARK: - Command Management

    /// T3 owns the saved list and the Run target. Keep local consoles after
    /// that list, including live runs whose scripts were deleted elsewhere.
    func syncScripts(_ scripts: [WireProjectScript], reconnecting: Bool) {
        guard reconnecting || scripts != lastScripts else { return }
        lastScripts = scripts
        primaryScriptID = scripts.first { $0.primary == true }?.id
        var byID = Dictionary(uniqueKeysWithValues: commands.map { ($0.id, $0) })
        var ordered: [Command] = []
        var seen = Set<UUID>()
        for script in scripts where seen.insert(script.id).inserted {
            let command = byID.removeValue(forKey: script.id)
                ?? Command(id: script.id, workspace: self, title: script.title, script: script.script)
            command.isProjectScript = true
            command.title = script.title
            command.script = script.script
            ordered.append(command)
        }

        var pending: [WireProjectScript] = []
        for command in commands where byID[command.id] != nil {
            if command.isProjectScript {
                guard command.isRunning else { continue }
                command.isProjectScript = false
                command.script = nil
            } else if let script = command.script, !script.isEmpty {
                pending.append(WireProjectScript(id: command.id, title: command.displayTitle, script: script))
            }
            ordered.append(command)
        }
        commands = ordered
        // Retain old scripts and the old Run preference until T3 echoes them.
        if let pendingPrimary, pendingPrimary == primaryScriptID || !commands.contains(where: { $0.id == pendingPrimary && $0.script != nil }) {
            self.pendingPrimary = nil
        }
        store?.scheduleSave()
        if !pending.isEmpty || pendingPrimary != nil {
            let change = ProjectScriptChange(workspaceID: id, primary: pendingPrimary, add: pending)
            importingScripts = Task { await writeScripts(change) }
        } else {
            importingScripts = nil
        }
    }

    /// An edit or delete during import must apply after the original script lands.
    func waitForImport(of command: Command) async -> HostReply {
        guard !command.isProjectScript, command.script != nil,
              let importingScripts else { return .done }
        return await importingScripts.value
    }

    func addConsole(title: String) -> Command {
        let command = Command(workspace: self, title: title, script: nil)
        commands.append(command)
        store?.scheduleSave()
        return command
    }

    func keepConsole(_ command: Command, title: String) {
        command.title = title
        command.script = nil
        command.isProjectScript = false
        if !commands.contains(where: { $0.id == command.id }) {
            commands.append(command)
        }
        store?.scheduleSave()
    }

    /// A terminal that isn't running anything, for a one-off script from a
    /// chat: a command named Terminal, or Terminal 2 and so on, with no script
    /// of its own. One is added when each is busy, so a script never stops
    /// another that's still running, such as a server.
    func idleTerminal() -> Command {
        let terminals = commands.filter { $0.script == nil && Self.terminalNumber($0.title) != nil }
        if let idle = terminals.first(where: { !$0.isRunning }) { return idle }
        let taken = Set(terminals.compactMap { Self.terminalNumber($0.title) })
        let number = (1...).first { !taken.contains($0) }!
        return addConsole(title: number == 1 ? "Terminal" : "Terminal \(number)")
    }

    /// 1 for "Terminal", N for "Terminal N", nil for any other name.
    private static func terminalNumber(_ title: String) -> Int? {
        if title == "Terminal" { return 1 }
        guard title.hasPrefix("Terminal "), let number = Int(title.dropFirst("Terminal ".count)), number > 1 else { return nil }
        return number
    }

    func moveConsole(_ command: Command, to index: Int) {
        guard let source = commands.firstIndex(where: { $0.id == command.id }) else { return }
        commands.remove(at: source)
        let start = commands.prefix(while: { $0.isProjectScript }).count
        commands.insert(command, at: min(max(index, start), commands.count))
        store?.scheduleSave()
    }

    func removeCommand(_ entry: Command) {
        entry.terminate()
        commands.removeAll { $0.id == entry.id }
        store?.scheduleSave()
    }
}

extension Workspace {
    func metadata(at index: Int) -> WorkspaceMetadata {
        WorkspaceMetadata(
            order: index,
            mainCheckouts: mainCheckouts,
            directory: (directory as NSString).abbreviatingWithTildeInPath,
            projectType: projectTypeRaw,
            projectIcon: projectType.iconName.isEmpty ? nil : projectType.iconName,
            customIconKey: customIconFilename,
            scratchpad: scratchpadDrafts,
            runningCommandCount: commands.count(where: \.isRunning)
        )
    }
}
