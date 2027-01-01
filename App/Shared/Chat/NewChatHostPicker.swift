import SwiftUI

struct NewChatHostPicker: View {
    let hosts: [HostClient]
    let host: HostClient
    let open: (WorkspaceRef) -> Void

    var body: some View {
        Menu {
            Picker("Host", selection: Binding(
                get: { host.id },
                set: { id in
                    guard let host = hosts.first(where: { $0.id == id }), host.canStartTask,
                          let workspaceID = host.defaultWorkspaceID else { return }
                    open(WorkspaceRef(hostID: id, workspaceID: workspaceID))
                }
            )) {
                ForEach(hosts) { host in
                    Label(host.name, systemImage: host.canStartTask ? host.icon.symbolName : "exclamationmark.triangle")
                        .tag(host.id)
                        .disabled(!host.canStartTask)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            NewChatPickerLabel(title: host.name) {
                Image(systemName: host.icon.symbolName)
                    .resizable()
                    .scaledToFit()
            }
        }
        .accessibilityLabel("Host")
        .accessibilityValue(host.name)
    }
}
