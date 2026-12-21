import SwiftUI

struct SettingsSheet: View {
    enum Page: Identifiable {
        case settings, hosts

        var id: Self { self }
    }

    let page: Page
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .settings: settings
                case .hosts: HostsScreen()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var settings: some View {
        Form {
            Section {
                NavigationLink {
                    HostsScreen()
                } label: {
                    Label("Hosts", systemImage: "server.rack")
                }
            }
            Section {
                SendModePicker()
            }
            Section("Task List") {
                TaskRowHostLabelPicker()
            }
            Section {
                DiffLayoutPicker()
            }
            DictationSettingsSection()
        }
        .contentMargins(.top, 10)
        .navigationTitle("Settings")
    }
}
