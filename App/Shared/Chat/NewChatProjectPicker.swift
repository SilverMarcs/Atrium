import SwiftUI
import UniformTypeIdentifiers

struct NewChatProjectPicker: View {
    #if os(macOS)
    @State private var showingFolderImporter = false
    #endif
    @State private var menuIcons: [UUID: Image] = [:]
    let hosts: HostDirectory
    let host: HostClient
    let draft: TaskDraft

    private var workspaces: [WireWorkspace] { host.tasks?.workspaces ?? [] }
    private var selectedWorkspace: WireWorkspace? { workspaces.first { $0.id == draft.workspaceID } }
    private var projectName: String { selectedWorkspace?.name ?? "Choose Project" }

    var body: some View {
        Menu {
            #if os(macOS)
            if host.isLocal {
                Button("Add Folder…", systemImage: "folder.badge.plus") { showingFolderImporter = true }
                Divider()
            }
            #endif
            Picker("Project", selection: Binding(
                get: { draft.workspaceID },
                set: { hosts.openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: $0)) }
            )) {
                ForEach(workspaces) { workspace in
                    Label {
                        Text(workspace.name)
                    } icon: {
                        menuIcons[workspace.id] ?? Image(systemName: "folder")
                    }
                    .tag(workspace.id)
                }
            }
            .pickerStyle(.inline)
            .labelStyle(.titleAndIcon)
            .labelsHidden()
        } label: {
            NewChatPickerLabel(title: projectName) {
                WorkspaceIcon(selectedWorkspace, on: host, size: 16)
            }
        }
        .menuOrder(.fixed)
        #if os(macOS)
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            Task { await hosts.openNewChat(inFolder: url, on: host) }
        }
        #endif
        .accessibilityLabel("Project")
        .accessibilityValue(projectName)
        .task(id: [host.id] + workspaces.map { $0.id.uuidString + ($0.faviconPath ?? "") }) {
            menuIcons = [:]
            for workspace in workspaces {
                guard !Task.isCancelled else { return }
                guard let path = workspace.faviconPath,
                      let data = await host.projectIcon(workspaceID: workspace.id, faviconPath: path),
                      !Task.isCancelled else { continue }
                menuIcons[workspace.id] = Self.menuIcon(data)
            }
        }
    }

    // Native menus use the image's intrinsic size and ignore SwiftUI frames.
    private static func menuIcon(_ data: Data) -> Image? {
        #if os(macOS)
        guard let image = NSImage(data: data) else { return nil }
        let side = max(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        image.size = CGSize(width: image.size.width * 18 / side, height: image.size.height * 18 / side)
        return Image(nsImage: image).renderingMode(.original)
        #else
        guard let image = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 18, height: 18)) else { return nil }
        return Image(uiImage: image).renderingMode(.original)
        #endif
    }
}
