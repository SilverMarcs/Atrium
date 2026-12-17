import SwiftUI

/// A project's icon, name and folder.
struct ProjectRow: View {
    let workspace: WireWorkspace
    let host: HostClient

    var body: some View {
        HStack {
            WorkspaceIcon(workspace, on: host)
            VStack(alignment: .leading) {
                Text(workspace.name)
                Text(workspace.directory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
        }
    }
}

/// T3 signs the image URL on the project's host, including for companions.
struct WorkspaceIcon: View {
    let host: HostClient
    let workspaceID: UUID?
    let faviconPath: String?
    @ScaledMetric private var size: CGFloat
    @State private var icon: Image?

    init(_ workspace: WireWorkspace?, on host: HostClient, size: CGFloat = 22, relativeTo style: Font.TextStyle = .body) {
        self.host = host
        workspaceID = workspace?.id
        faviconPath = workspace?.faviconPath
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    var body: some View {
        Group {
            if let icon {
                icon.renderingMode(.original).resizable().scaledToFit()
                    .clipShape(.rect(cornerRadius: size / 4))
            } else {
                Image(systemName: "folder").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: [host.id, workspaceID?.uuidString, faviconPath]) {
            icon = nil
            guard let workspaceID, let faviconPath,
                  let data = await host.projectIcon(workspaceID: workspaceID, faviconPath: faviconPath),
                  !Task.isCancelled else { return }
            icon = Image(data: data)
        }
    }
}
