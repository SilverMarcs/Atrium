import SwiftUI
import UniformTypeIdentifiers

struct NewChatProjectPicker: View {
    #if os(macOS)
    @State private var showingFolderImporter = false
    #endif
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
                    Text(workspace.name).tag(workspace.id)
                }
            }
            .pickerStyle(.inline)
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
    }
}
