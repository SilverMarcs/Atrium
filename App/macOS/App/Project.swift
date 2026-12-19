import AppKit
import Observation

/// A project open in the window, on whichever host it lives: its inspector
/// and editor state, and the checkouts it shows. Reads everything from its
/// host's client and changes things through requests.
@MainActor
@Observable
final class Project: Identifiable {
    let host: HostClient
    let workspaceID: UUID
    weak var app: AppModel?
    private var commandSelections: [String: UUID] = [:]
    var selectedCommand: UUID? {
        get { app?.selectedTask.flatMap { commandSelections[$0.task.id] } }
        set {
            if let id = app?.selectedTask?.task.id { commandSelections[id] = newValue }
        }
    }
    let editor = ProjectEditor()
    @ObservationIgnored private(set) lazy var fileTree = FileTreeModel(project: self)
    @ObservationIgnored private(set) lazy var git = GitInspectorState(project: self)

    init(host: HostClient, workspaceID: UUID) {
        self.host = host
        self.workspaceID = workspaceID
    }

    var id: WorkspaceRef { WorkspaceRef(hostID: host.id, workspaceID: workspaceID) }
    var workspace: WireWorkspace? { host.workspace(workspaceID) }
    var path: String { workspace?.path ?? "" }
    /// The checkouts shown, shared with the host's other pages of the project.
    var scope: ProjectScope { host.scope(for: workspaceID) }
    var gitScope: GitScope { scope.gitScope }
    /// The project folder through its chosen checkout.
    var root: URL { scope.root }
    /// The project's repositories, once its host has sent their status.
    var repositories: [GitRepositoryStatus]? { scope.repositories }
    var commands: [WireCommand] {
        let taskID = app?.selectedTask?.task.id
        return host.commands[workspaceID]?.filter { $0.taskID == nil || $0.taskID == taskID } ?? []
    }
    var selectedTerminal: WireCommand? { commands.first { $0.taskID != nil && $0.id == selectedCommand } }
    var defaultCommand: WireCommand? { commands.first(where: \.isDefault) }
    /// Whether the project has commands, counting ones its host hasn't sent
    /// yet, so what shows for them doesn't flash in once they load.
    var mayHaveCommands: Bool { host.commands[workspaceID].map { !$0.isEmpty } ?? true }
    /// Only a project on this Mac's own host can be edited.
    var isLocal: Bool { host.isLocal }

    func git(_ operation: GitOperation, in repository: URL) async throws -> GitReply {
        try await host.git(operation, in: repository, workspace: workspaceID)
    }

    func files(_ request: FileRequest) async throws -> FileReply {
        try await host.files(request, in: workspaceID)
    }

    func send(_ action: WorkspaceAction) {
        host.send(.workspace(id: workspaceID, action: action))
    }

    func send(_ action: CommandAction, to command: WireCommand) {
        host.send(.command(workspaceID: workspaceID, commandID: command.id, action: action))
    }

    func run(_ command: WireCommand, script: String? = nil) {
        guard let app, let item = app.selectedTask, !TaskDraft.isDraftID(item.task.id) else {
            host.actionError = "Choose an active chat to run a command."
            return
        }
        Task {
            do {
                let id: UUID
                if let script {
                    id = try await host.newTerminal(in: workspaceID, taskID: item.task.id, script: script)
                } else {
                    id = try await host.run(command.id, in: workspaceID, taskID: item.task.id)
                }
                guard app.selectedTask?.id == item.id else { return }
                selectedCommand = id
                app.showCommandOutput(in: self)
            } catch { host.actionError = error.localizedDescription }
        }
    }

    func console(for command: WireCommand) -> CommandConsole {
        .of(command.id, in: workspaceID, on: host)
    }

    /// Stops a running command, or runs one that isn't.
    func toggle(_ command: WireCommand) {
        if command.isRunning { send(.stop, to: command) } else { run(command) }
    }

    /// Selects a file in the file tree, which the caller then shows.
    func reveal(_ url: URL) {
        fileTree.reveal(url)
    }

    /// Opens a link from chat or command output: a web page or HTML file in
    /// `browse`, the chat's browser, when there is one, and otherwise web pages
    /// in the system's browser; other files in the project in its editor, and
    /// elsewhere on this Mac in Finder. Relative paths resolve from
    /// `directory`, or the project folder.
    func openLink(_ link: String, from directory: String? = nil, browse: ((URL) -> Void)? = nil) {
        if let url = URL(string: link), url.isWebPage {
            if let browse { browse(url) } else { NSWorkspace.shared.open(url) }
            return
        }
        let directory = directory.flatMap { $0.isEmpty ? nil : $0 } ?? root.filePath
        Task {
            let location: (path: String, line: Int?)?
            let isInProject: Bool
            if case .location(let path, let line) = try? await files(.resolveLink(link, directory: directory)) {
                (location, isInProject) = ((path, line), true)
            } else {
                (location, isInProject) = (isLocal ? FileService.resolve(link, relativeTo: [directory], access: nil) : nil, false)
            }
            guard let location else {
                // Not a file, such as a mail address, which goes to its default app.
                if isLocal, let url = URL(string: link), url.scheme != nil { NSWorkspace.shared.open(url) }
                return
            }
            let file = URL(filePath: location.path)
            // A link to a line in a page is to its source.
            if let browse, location.line == nil, file.isHTMLFile {
                browse(file)
            } else if isInProject {
                editor.openFile(file, scrollToLine: location.line)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }
    }
}
