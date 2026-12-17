import SwiftUI
import UniformTypeIdentifiers

/// T3 projects, in the order received from the selected host.
struct ProjectsSheet: View {
    let hosts: HostDirectory
    @Environment(\.dismiss) private var dismiss
    @State private var hostID: String?
    @State private var renaming: WireWorkspace?
    @State private var name = ""
    @State private var showingFolderImporter = false
    @State private var foldersWorkspace: WireWorkspace?

    private var host: HostClient? { hosts.host(hostID) }
    private var connectedHosts: [HostClient] { hosts.hosts.filter(\.isConnected) }

    var body: some View {
        let workspaces = host?.tasks?.workspaces ?? []
        NavigationStack {
            List {
                if let host {
                    ForEach(workspaces) { workspace in
                        ProjectNewChatButton(workspace: workspace, host: host) {
                            hosts.openNewChat(in: WorkspaceRef(hostID: host.id, workspaceID: workspace.id))
                            dismiss()
                        }
                        .contextMenu {
                            ProjectMenu(workspace: workspace, host: host) {
                                name = workspace.name
                                renaming = workspace
                            } editFolders: {
                                foldersWorkspace = workspace
                            }
                        }
                    }
                }
            }
            // Projects changed on the host slide into place.
            .animation(.default, value: workspaces.map(\.id))
            .overlay {
                if let host, workspaces.isEmpty {
                    ContentUnavailableView(
                        "No Projects",
                        systemImage: "folder",
                        description: Text(host.isLocal ? "Add a folder to start tasks in it." : "Add projects in Diffs on \(host.name).")
                    )
                }
            }
            .navigationTitle("Projects")
            #if os(iOS)
            // The title menu switches hosts, as it filters them in the task list.
            .navigationSubtitle(host?.name ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                ProjectsHostPicker(hosts: connectedHosts, selection: $hostID)
            }
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
                #else
                // Mac sheets keep their controls in the bottom bar.
                if connectedHosts.count > 1 {
                    ToolbarItem {
                        ProjectsHostPicker(hosts: connectedHosts, selection: $hostID)
                            .labelsHidden()
                            .fixedSize()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .close) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                #endif
                if host?.isLocal == true {
                    ToolbarItem {
                        Button("Add Project…", systemImage: "folder.badge.plus") { showingFolderImporter = true }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 460)
        #endif
        // The folders picked make one project, which Folders… changes later.
        .fileImporter(isPresented: $showingFolderImporter, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            host?.send(.addWorkspace(paths: urls.map { $0.path(percentEncoded: false) }))
        }
        .sheet(item: $foldersWorkspace) { workspace in
            if let host {
                ProjectFoldersSheet(host: host, workspaceID: workspace.id)
            }
        }
        .alert("Rename Project", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { workspace in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { host?.send(T3Action.workspace(id: workspace.id, action: .rename(name))) }
        } message: { _ in
            Text("Leave it empty to use the primary folder’s name.")
        }
        .alert("Couldn’t Update Project", isPresented: Binding(
            get: { hosts.actionError != nil },
            set: { if !$0 { hosts.actionError = nil } }
        )) {
            Button("OK") { hosts.actionError = nil }
        } message: {
            Text(hosts.actionError ?? "")
        }
        .onAppear {
            hostID = hosts.visibleTask?.hostID ?? hosts.visibleHosts.first(where: \.isConnected)?.id
        }
    }
}

private struct ProjectNewChatButton: View {
    let workspace: WireWorkspace
    let host: HostClient
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProjectRow(workspace: workspace, host: host)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
        // List buttons draw their label in the tint, so the row keeps the
        // regular text colors instead of the accent.
        .tint(.primary)
        .disabled(!host.canStartTask)
        .accessibilityHint("Starts a new chat in this project.")
    }
}

/// The host whose projects the sheet lists.
private struct ProjectsHostPicker: View {
    let hosts: [HostClient]
    @Binding var selection: String?

    var body: some View {
        Picker("Host", selection: $selection) {
            ForEach(hosts) { host in
                Label(host.name, systemImage: host.icon.symbolName).tag(Optional(host.id))
            }
        }
    }
}

private struct ProjectMenu: View {
    let workspace: WireWorkspace
    let host: HostClient
    let rename: () -> Void
    let editFolders: () -> Void

    var body: some View {
        Button("Rename…", systemImage: "pencil", action: rename)
        Button("Folders…", systemImage: "folder", action: editFolders)

        if host.isLocal {
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                host.send(.workspace(id: workspace.id, action: .remove))
            }
        }
    }
}
