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
    case commands(WorkspaceRef, taskID: String)
    case command(WorkspaceRef, commandID: UUID)
    /// A folder, or for nil what the project's scope shows.
    case files(WorkspaceRef, folder: String? = nil)
    case file(WorkspaceRef, path: String, line: Int? = nil)
    case search(WorkspaceRef)
    case task(TaskRef)
    case livePreview(TaskRef, LivePreviewSource)
    /// One of a task's pull requests, by its link.
    case pullRequest(TaskRef, url: URL)
}
