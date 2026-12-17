import Foundation

/// Changes a host's projects and their saved commands for clients. Adding
/// and removing projects and choosing icons from files stay with the host.
@MainActor
struct WorkspaceService {
    let workspaces: WorkspaceStore

    /// The folders' paths as the host spells them, each once in the order
    /// given, or nil when one isn't a folder.
    static func folders(_ paths: [String]) -> [String]? {
        var folders: [String] = []
        for path in paths {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            let folder = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath().filePath
            if !folders.contains(folder) { folders.append(folder) }
        }
        return folders
    }

    func perform(_ action: WorkspaceAction, on workspace: Workspace, isLocal: Bool) async -> HostReply {
        defer { workspaces.scheduleSave() }
        switch action {
        case .setFolders, .remove:
            return .unsupported
        case .addToScratchpad(let text, let images):
            guard images.count <= HostProtocol.maxPromptImages else {
                return .failed(message: "A draft can have up to \(HostProtocol.maxPromptImages) images.")
            }
            do { try workspace.addToScratchpad(text, images: images) }
            catch { return .failed(message: error.localizedDescription) }
        case .editScratchpadDraft(let id, let text):
            workspace.editScratchpadDraft(id, text: text)
        case .removeScratchpadDraft(let id):
            guard let draft = workspace.removeScratchpadDraft(id) else {
                return .failed(message: "This draft is no longer in the scratchpad.")
            }
            return .queuedPrompt(text: draft.text, images: draft.images)
        case .setProjectType(let raw):
            workspace.projectTypeRaw = ProjectType(rawValue: raw)?.rawValue ?? ProjectType.unknown.rawValue
        case .detectProjectType:
            workspace.detectProjectType()
        case .setIcon(let path):
            guard isLocal else { return .hostOnly }
            do {
                try workspace.setCustomIcon(from: URL(filePath: path))
                if workspace.projectType == .none { workspace.detectProjectType() }
            } catch {
                return .failed(message: error.localizedDescription)
            }
        case .clearIcon:
            workspace.clearCustomIcon()
        case .move(let index):
            guard let source = workspaces.workspaces.firstIndex(of: workspace) else { break }
            let destination = min(max(index, 0), workspaces.workspaces.count)
            workspaces.moveWorkspaces(from: IndexSet(integer: source), to: destination > source ? destination + 1 : destination)
        case .addCommand(let title, let script):
            guard let script, !script.isEmpty else { return .command(id: workspace.addConsole(title: title).id) }
            return await workspace.writeScripts(.init(workspaceID: workspace.id, create: .init(title: title, script: script)))
        case .runInTerminal(let directory, let script):
            guard workspace.access.allows(directory) else {
                return .failed(message: "That folder isn’t part of this project.")
            }
            let terminal = workspace.idleTerminal()
            terminal.run(in: directory, script: script)
            return .command(id: terminal.id)
        case .idleTerminal:
            return .command(id: workspace.idleTerminal().id)
        }
        return .done
    }

    func perform(_ action: CommandAction, on command: Command, in workspace: Workspace) async -> HostReply {
        switch action {
        case .update, .move, .remove, .setDefault:
            let reply = await workspace.waitForImport(of: command)
            guard case .done = reply else { return reply }
        default: break
        }
        switch action {
        case .run(let directory, let script):
            guard workspace.access.allows(directory) else {
                return .failed(message: "That folder isn’t part of this project.")
            }
            command.run(in: directory, script: script)
        case .stop:
            command.stop()
        case .clear:
            command.clearOutput()
        case .update(let title, let script):
            if let script, !script.isEmpty {
                let entry = WireProjectScript(id: command.id, title: title, script: script)
                let change = command.isProjectScript ? ProjectScriptChange(workspaceID: workspace.id, edit: entry)
                    : ProjectScriptChange(workspaceID: workspace.id, add: [entry])
                return await workspace.writeScripts(change)
            }
            if command.isProjectScript {
                let reply = await workspace.writeScripts(.init(workspaceID: workspace.id, remove: command.id))
                guard case .done = reply else { return reply }
            }
            workspace.keepConsole(command, title: title)
        case .setDefault:
            return await workspace.writeScripts(.init(workspaceID: workspace.id, primary: command.id))
        case .move(let index):
            if command.isProjectScript {
                return await workspace.writeScripts(.init(workspaceID: workspace.id, move: .init(id: command.id, index: index)))
            }
            workspace.moveConsole(command, to: index)
        case .remove:
            if command.isProjectScript {
                let reply = await workspace.writeScripts(.init(workspaceID: workspace.id, remove: command.id))
                guard case .done = reply else { return reply }
            }
            workspace.removeCommand(command)
        }
        return .done
    }
}
