import Foundation

/// Destinations pushed within a task's detail column, each in a project on one host.
enum Route: Hashable {
    case sourceControl(WorkspaceRef)
    /// One of the project's folders, by its `ProjectFolder.key`, out of
    /// Source Control's list of them.
    case repositoryChanges(WorkspaceRef, folder: URL)
    /// A checkout's commits, newest first.
    case commitLog(WorkspaceRef, repository: URL)
    /// The files a commit changed in a checkout.
    case commit(WorkspaceRef, repository: URL, hash: String, subject: String)
    /// A checkout with its uncommitted changes against `base`, or the
    /// branch it left when nil, as a pull request would show it.
    case review(WorkspaceRef, repository: URL, base: String? = nil)
    case fileDiff(WorkspaceRef, file: GitChangedFile, repository: URL, stage: GitDiffStage)
    /// The project's commands, with the background shells of the chat it opened from.
    case commands(WorkspaceRef, taskID: String)
    case command(WorkspaceRef, commandID: UUID)
    case backgroundSession(WorkspaceRef, taskID: String, sessionID: String)
    /// A folder, or for nil what the project's scope shows.
    case files(WorkspaceRef, folder: String? = nil)
    case file(WorkspaceRef, path: String, line: Int? = nil)
    case search(WorkspaceRef)
    case task(TaskRef)
    /// One of a task's pull requests, by its link.
    case pullRequest(TaskRef, url: URL)
}

#if DEBUG
extension Route {
    /// A screen of the opened task's project to show at launch, named by
    /// `ATRIUM_DEBUG_ROUTE`: files, search, sourceControl, commands or
    /// pullRequest, its first.
    static func debugLaunch(for ref: TaskRef, in hosts: HostDirectory) -> Route? {
        guard let name = ProcessInfo.processInfo.environment["ATRIUM_DEBUG_ROUTE"],
              let host = hosts.host(ref.hostID), let task = host.task(ref.taskID) else { return nil }
        if name == "pullRequest" { return task.pullRequests.first.map { .pullRequest(ref, url: $0.url) } }
        guard let workspace = task.workspace(on: host) else { return nil }
        let project = WorkspaceRef(hostID: host.id, workspaceID: workspace.id)
        switch name {
        case "files": return .files(project)
        case "search": return .search(project)
        case "sourceControl": return .sourceControl(project)
        case "commands": return .commands(project, taskID: ref.taskID)
        default: return nil
        }
    }
}

private extension WireTask {
    func workspace(on host: HostClient) -> WireWorkspace? { host.workspace(workspaceID) }
}
#endif
