import SwiftUI

extension EnvironmentValues {
    /// Opens one of the subagents of the task on screen, over that task.
    @Entry var openSubagent: (TaskRef) -> Void = { _ in }
    /// Opens the side chat of the task on screen, over that task.
    @Entry var openSideChat: (TaskRef) -> Void = { _ in }
    /// Opens a new side chat in place of the one on screen.
    @Entry var replaceSideChat: (TaskRef) -> Void = { _ in }
    /// Opens one of a project's commands over the task on screen, as a
    /// command a "! " draft ran.
    @Entry var openCommand: (WorkspaceRef, UUID) -> Void = { _, _ in }
    /// Opens the page of one of a task's pull requests, by its link, over
    /// the task on screen, as a link to it in a reply does.
    @Entry var openPullRequest: (TaskRef, URL) -> Void = { _, _ in }
}
