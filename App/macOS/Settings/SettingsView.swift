import SwiftUI

struct SettingsView: View {
    private enum Pane: Hashable {
        case general, t3, remote, updates
    }

    @State private var selection: Pane? = .general

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("General", systemImage: "gearshape.fill").tag(Pane.general)
                Label("T3 Code", systemImage: "puzzlepiece.extension.fill").tag(Pane.t3)
                Label("Remote", systemImage: "network").tag(Pane.remote)
                Label("Updates", systemImage: "arrow.down.circle.fill").tag(Pane.updates)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 215, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch selection ?? .general {
                case .general: GeneralSettingsView()
                case .t3: T3SettingsView()
                case .remote: RemoteSettingsView()
                case .updates: UpdatesSettingsView()
                }
            }
            .frame(minWidth: 460, minHeight: 480)
        }
        .navigationSplitViewStyle(.balanced)
    }
}
