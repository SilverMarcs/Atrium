import SwiftDictationUI
import SwiftUI

struct SettingsSheet: View {
    enum Page: Identifiable {
        case settings, hosts

        var id: Self { self }
    }

    let page: Page
    @Environment(\.dismiss) private var dismiss
    @Environment(HostDirectory.self) private var hosts
    @Environment(DictationSettings.self) private var dictation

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
                if page == .settings, !hosts.overloadedHosts.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        HostLoadButton(hosts: hosts.overloadedHosts)
                    }
                }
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
            AgentUsageSections()
            Section {
                SendModePicker()
                TaskRowHostLabelPicker()
                DiffLayoutPicker()
            }
            Section {
                NavigationLink {
                    Form { DictationSettingsSection(showsHeader: false, usage: "Enables dictation in the composer") }
                        .contentMargins(.top, 10)
                        .navigationTitle("Dictation")
                } label: {
                    LabeledContent {
                        Text(dictation.isEnabled ? "On" : "Off")
                    } label: {
                        Label("Dictation", systemImage: "mic")
                    }
                }
            }
        }
        .contentMargins(.top, 10)
        .navigationTitle("Settings")
    }
}
