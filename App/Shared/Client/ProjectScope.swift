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

    /// The project's folders as pickers list them: those the task this scope
    /// follows didn't change, in the project's order, then the repositories
    /// it changed files in, the most recently changed first. A task working
    /// in a linked worktree offers only the repositories it locks, unsplit.
    var pickableFolders: (unchanged: [ProjectFolder], changed: [ProjectFolder]) {
        let folders = folders
        let locked = lockedFolders(of: folders)
        guard locked.isEmpty else { return (locked, []) }
        let changed = changedRepositoryURLs.compactMap { repository in folders.first { $0.status?.mainRepositoryURL == repository } }
        return (folders.filter { !changed.contains($0) }, changed)
    }

    /// The folders the followed task's changes are in: the repositories it
    /// works in or changed files in, in the project's order. Every folder
    /// for a task that hasn't touched one, or when none is followed.
    var taskFolders: [ProjectFolder] {
        let folders = folders
        let repositories = Set(changedRepositoryURLs + [worktreeRepository].compactMap(\.self))
        let touched = folders.filter { repositories.contains($0.key) }
        return touched.isEmpty ? folders : touched
    }

    /// How many folders pickers offer.
    var pickableFolderCount: Int {
        let (unchanged, changed) = pickableFolders
        return unchanged.count + changed.count
    }

    /// Main checkouts of the repositories the followed task changed files in.
    private var changedRepositoryURLs: [URL] = []
    /// The task followed and the checkouts last shown for it.
    @ObservationIgnored private var followed: (taskID: String, checkouts: Set<TaskCheckout>)?

    /// The repository whose linked worktree the followed task works in. Its
    /// agent picked its checkouts, so the project's pages offer only the
    /// repositories it works in, each without another branch or worktree to pick.
    private var worktreeRepository: URL?

    /// The folders of the repositories a task working in a linked worktree
    /// keeps as its agent left them: the one it works in and those it
    /// changed files in. Empty for any other task.
    private func lockedFolders(of folders: [ProjectFolder]) -> [ProjectFolder] {
        guard let worktreeRepository else { return [] }
        let repositories = changedRepositoryURLs.contains(worktreeRepository) ? changedRepositoryURLs : [worktreeRepository] + changedRepositoryURLs
        return repositories.compactMap { repository in folders.first { $0.status?.mainRepositoryURL == repository } }
    }

    /// Whether a repository's branch and worktree stay as the followed task's agent left them.
    func isLocked(_ status: GitRepositoryStatus) -> Bool {
        lockedFolders(of: folders).contains { $0.key == status.mainRepositoryURL }
    }

    /// Shows the task coming on screen unless it's the one followed, which
    /// keeps the checkouts picked since, as after Source Control was open.
    func follow(_ task: WireTask) {
        if followed?.taskID != task.id { show(task) }
    }

    /// Shows the checkouts a task works in as it opens: each repository it
    /// changed files in through the checkout it changed them in, every other
    /// one through its main checkout, and the one it works in now picked.
    func show(_ task: WireTask) {
        followed = nil
        update(task)
    }

    /// Keeps up with the task shown as it works. What's shown changes again
    /// only once it changes files in another checkout or moves to one, so a
    /// checkout picked in between stays, and an agent going back and forth
    /// between its checkouts doesn't switch them each time.
    func update(_ task: WireTask) {
        let changed = task.changedCheckouts ?? []
        let repositories = changed.map(\.repository)
        if repositories != changedRepositoryURLs { changedRepositoryURLs = repositories }
        let worktreeRepository = task.checkout?.worktree == nil ? nil : task.checkout?.repository
        if worktreeRepository != self.worktreeRepository { self.worktreeRepository = worktreeRepository }
        // A task in none of the project's repositories shows them all through
        // their main checkouts, not as the last task shown left them.
        let checkouts = changed + (task.checkout.map { [$0] } ?? [])
        if let followed, followed.taskID == task.id, followed.checkouts == Set(checkouts) { return }
        followed = (task.id, Set(checkouts))
        worktrees = [:]
        for checkout in checkouts {
            worktrees[checkout.repository] = checkout.worktree?.standardizedFileURL
        }
        selectedFolder = task.checkout?.repository
    }

    /// Stops following the task shown, once another project's or none is.
    func release() {
        followed = nil
        if !changedRepositoryURLs.isEmpty { changedRepositoryURLs = [] }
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
