import SwiftUI

/// The title Source Control, Files, Search and Commands share: the branch the project's
/// scope shows, its repository under it when the project holds more than one,
/// and a title menu picking the branch
/// or worktree and the repository, the same on every page. The menu is left
/// out when there's nothing to pick, since an empty one still shows as a menu.
/// It presents what picking a branch asks to confirm, and its errors.
/// A Source Control page of one repository is titled by that repository,
/// with what its changes add and remove and the commits to push and pull,
/// and its menu picks just the branch.
private struct ProjectScopeTitle: ViewModifier {
    @State private var source: SourceControl
    let placeholder: String
    let title: String?
    /// The `ProjectFolder.key` of the repository a Source Control page
    /// shows, or nil for the folder the scope picks.
    let folder: URL?
    let onNewBranch: (() -> Void)?

    init(source: SourceControl, placeholder: String, title: String?, folder: URL? = nil, onNewBranch: (() -> Void)?) {
        _source = State(initialValue: source)
        self.placeholder = placeholder
        self.title = title
        self.folder = folder
        self.onNewBranch = onNewBranch
    }

    func body(content: Content) -> some View {
        let folders = source.scope.folders
        let selected: ProjectFolder? = if source.repositories == nil { nil } else if let folder { source.scope.folder(folder) } else { source.scope.selected }
        let status = selected?.status
        let repository = title == nil && status != nil && folders.count > 1 ? selected?.name : nil
        // A Source Control page also says what its repository's changes add and remove.
        let counts = folder == nil ? nil : status?.changeSummary
        let titled = content
            .navigationTitle(title ?? status?.shownBranch ?? selected?.name ?? placeholder)
            .navigationSubtitle([repository, counts].compactMap(\.self).joined(separator: " · "))
            .toolbarTitleDisplayMode(.inline)
            .task(id: source.scope.gitScope) {
                await source.host.follow(.git(source.scope.gitScope))
            }
            .sourceControlAlerts(source)
        // A task's worktree offers no branches, leaving only the folders to pick.
        let branching = status.flatMap { source.scope.isLocked($0) ? nil : $0 }
        let folderCount = folder == nil ? source.scope.pickableFolderCount : 1
        if title == nil, selected != nil, (onNewBranch != nil && branching != nil) || BranchMenuItems.hasChoices(in: branching, folderCount: folderCount) {
            titled.toolbarTitleMenu {
                BranchMenuItems(source: source, status: branching, onNewBranch: onNewBranch, showsFolders: folder == nil)
            }
        } else {
            titled
        }
    }
}

extension View {
    /// Titles a page of a project by the branch and repository its scope shows.
    /// - Parameters:
    ///   - placeholder: The title until the project's status arrives.
    ///   - title: A title of its own in place of the branch and its menu, as a
    ///     subfolder in Files has.
    func projectScopeTitle(host: HostClient, workspaceID: UUID, placeholder: String, title: String? = nil) -> some View {
        modifier(ProjectScopeTitle(
            source: SourceControl(host: host, workspaceID: workspaceID), placeholder: placeholder, title: title, onNewBranch: nil
        ))
    }

    /// Titles the page showing `source`, which also presents what it asks to
    /// confirm and its errors.
    /// - Parameters:
    ///   - folder: The `ProjectFolder.key` of the repository the page shows.
    ///   - onNewBranch: Asks for a new branch's name.
    func projectScopeTitle(_ source: SourceControl, folder: URL, placeholder: String, onNewBranch: @escaping () -> Void) -> some View {
        modifier(ProjectScopeTitle(source: source, placeholder: placeholder, title: nil, folder: folder, onNewBranch: onNewBranch))
    }
}
