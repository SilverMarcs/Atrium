import Foundation
import Observation

/// One of a project's folders as this device shows it: a repository, seen
/// through the checkout chosen for it, or a plain folder.
struct ProjectFolder: Identifiable, Equatable, Sendable {
    /// The folder as the project lists it.
    let path: URL
    /// Its repository's status, or nil for a plain folder or before the host
    /// has sent it.
    let status: GitRepositoryStatus?

    var id: String { path.filePath }
    var name: String { path.lastPathComponent }
    /// What picks it: its repository's main checkout, or else the folder.
    var key: URL { status?.mainRepositoryURL ?? path }
    /// Where its files are: the checkout shown, or the folder itself.
    var root: URL { status?.repositoryRootURL ?? path }
}

/// Which checkouts of a project this device shows, shared by every page of the
/// project: Source Control, Files, Search and Commands. A repository is seen
/// through its main checkout unless a linked worktree was chosen for it, by
/// the user or by following a task that works there.
///
/// Every page shows the folder picked, or else the primary one. Source
/// Control shows it when it's a repository.
@MainActor
@Observable
final class ProjectScope {
    let workspaceID: UUID
    /// Main checkout → linked worktree shown instead.
    private(set) var worktrees: [URL: URL] = [:]
    /// The `ProjectFolder.key` of the folder picked, or nil for the primary one.
    var selectedFolder: URL?
    @ObservationIgnored private weak var host: HostClient?

    init(host: HostClient, workspaceID: UUID) {
        self.host = host
        self.workspaceID = workspaceID
    }

    var gitScope: GitScope { GitScope(workspaceID: workspaceID, worktrees: worktrees) }
    /// The project's repositories, once its host has sent their status.
    var repositories: [GitRepositoryStatus]? { host?.gitStatuses[gitScope] }

    /// The project's folders, the primary one first.
    var folders: [ProjectFolder] {
        let statuses = repositories ?? []
        return (host?.workspace(workspaceID)?.folders ?? []).map { path in
            ProjectFolder(path: URL(filePath: path, directoryHint: .isDirectory), status: statuses.first { $0.projectFolder == path })
        }
    }

    /// The folder every page shows: the one picked, else the primary one.
    var selected: ProjectFolder? {
        let folders = folders
        return folders.first { $0.key.filePath == selectedFolder?.filePath } ?? folders.first
    }

    /// The primary folder through the checkout chosen for it. Commands run
    /// here, and the editor and links resolve against it.
    var root: URL { folders.first?.root ?? URL(filePath: "/") }

    /// The folder Files and Search show: the one picked, through its chosen checkout.
    var filesRoot: URL { selected?.root ?? root }

    /// The folder with a `ProjectFolder.key`.
    func folder(_ key: URL) -> ProjectFolder? {
        folders.first { $0.key == key }
    }

    /// Names what the project's pages show: its branch, after the folder's
    /// name when the project has several. Nil while the status hasn't arrived.
    var title: String? {
        guard let selected else { return nil }
        let branch = selected.status?.shownBranch
        guard folders.count > 1 else { return branch }
        return [selected.name, branch].compactMap(\.self).joined(separator: " · ")
    }

    /// A task in a linked worktree keeps the inspector on that checkout.
    var taskFolders: [ProjectFolder] {
        let folders = folders
        guard let worktreeRepository,
              let folder = folders.first(where: { $0.key == worktreeRepository }) else { return folders }
        return [folder]
    }

    var pickableFolderCount: Int { taskFolders.count }

    @ObservationIgnored private var followed: (taskID: String, checkout: TaskCheckout?)?
    private var worktreeRepository: URL?

    func isLocked(_ status: GitRepositoryStatus) -> Bool {
        status.mainRepositoryURL == worktreeRepository
    }

    /// Shows the task coming on screen unless it's the one followed, which
    /// keeps the checkouts picked since, as after Source Control was open.
    func follow(_ task: WireTask) {
        if followed?.taskID != task.id { show(task) }
    }

    /// Select the checkout T3 reports when opening the task.
    func show(_ task: WireTask) {
        followed = nil
        update(task)
    }

    /// Preserve a manually selected folder until the task or its checkout changes.
    func update(_ task: WireTask) {
        if let followed, followed.taskID == task.id, followed.checkout == task.checkout { return }
        followed = (task.id, task.checkout)
        if let checkout = task.checkout, let worktree = checkout.worktree {
            worktreeRepository = checkout.repository
            worktrees = [checkout.repository: worktree.standardizedFileURL]
        } else {
            worktreeRepository = nil
            worktrees = [:]
        }
        selectedFolder = task.checkout?.repository
    }

    /// Stops following the task shown, once another project's or none is.
    func release() {
        followed = nil
        if worktreeRepository != nil { worktreeRepository = nil }
    }

    /// Shows a repository through one of its linked worktrees, or through its
    /// main checkout for nil, and picks it.
    func showWorktree(_ worktree: URL?, of repository: URL) {
        worktrees[repository] = worktree?.standardizedFileURL
        selectedFolder = repository
    }
}

extension HostClient {
    /// The checkouts this device shows of one of the host's projects, shared
    /// by every page of it.
    func scope(for workspaceID: UUID) -> ProjectScope {
        if let scope = scopes[workspaceID] { return scope }
        let scope = ProjectScope(host: self, workspaceID: workspaceID)
        scopes[workspaceID] = scope
        return scope
    }
}
