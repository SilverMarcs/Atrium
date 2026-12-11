import SwiftUI

/// Source control for one project: the folders its task touched (all of
/// them when it touched none) as a list, each opening its changes alone, as
/// the Mac's Changes tab does. Just one such folder shows its changes
/// right away.
struct SourceControlScreen: View {
    let host: HostClient
    let workspaceID: UUID
    @State private var scope: ProjectScope

    init(host: HostClient, workspaceID: UUID) {
        self.host = host
        self.workspaceID = workspaceID
        _scope = State(initialValue: host.scope(for: workspaceID))
    }

    var body: some View {
        let folders = scope.taskFolders
        if folders.count > 1 {
            RepositoryList(workspace: WorkspaceRef(hostID: host.id, workspaceID: workspaceID), folders: folders, isLoaded: scope.repositories != nil)
                .projectScopeTitle(host: host, workspaceID: workspaceID, placeholder: "Source Control", title: "Source Control")
        } else if let folder = folders.first {
            RepositoryChangesScreen(host: host, workspaceID: workspaceID, folder: folder.key)
        } else {
            ContentUnavailableView("No Folders", systemImage: "folder")
                .projectScopeTitle(host: host, workspaceID: workspaceID, placeholder: "Source Control", title: "Source Control")
        }
    }
}

/// The folders Source Control lists, each opening its changes.
private struct RepositoryList: View {
    let workspace: WorkspaceRef
    let folders: [ProjectFolder]
    let isLoaded: Bool

    var body: some View {
        List(isLoaded ? folders : []) { folder in
            NavigationLink(value: Route.repositoryChanges(workspace, folder: folder.key)) {
                RepositoryRow(folder: folder)
            }
        }
        .overlay {
            if !isLoaded {
                ProgressView()
                    .controlSize(.large)
            }
        }
    }
}

/// A folder in Source Control's list: its name, dimmed when there's nothing
/// to commit, push or pull, its branch and the commits it's ahead and
/// behind, then what its uncommitted changes add and remove.
private struct RepositoryRow: View {
    let folder: ProjectFolder

    var body: some View {
        let status = folder.status
        HStack(spacing: 8) {
            Label {
                Text(folder.name)
                    .foregroundStyle(status?.isUnsettled == true ? .primary : .secondary)
                    .lineLimit(1)
                Text(status?.branchSummary ?? "Not a Git Repository")
                    .lineLimit(1)
            } icon: {
                Image(systemName: "folder")
            }
            Spacer(minLength: 4)
            if let lines = status?.uncommittedLines, !lines.isEmpty {
                LineCounts(added: lines.added, removed: lines.removed)
                    .font(.subheadline)
            }
        }
    }
}
