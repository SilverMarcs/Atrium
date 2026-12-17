import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsView()
            }
            Tab("Remote", systemImage: "network") {
                RemoteSettingsView()
            }
            Tab("Updates", systemImage: "arrow.down.circle") {
                UpdatesSettingsView()
            }
        }
        .symbolVariant(.none)
        .frame(width: 540, height: 460)
    }
}
