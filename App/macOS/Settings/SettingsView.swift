import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape.fill") {
                GeneralSettingsView()
            }
            Tab("Remote", systemImage: "network") {
                RemoteSettingsView()
            }
            Tab("Updates", systemImage: "arrow.down.circle.fill") {
                UpdatesSettingsView()
            }
        }
        .frame(width: 540, height: 460)
    }
}
