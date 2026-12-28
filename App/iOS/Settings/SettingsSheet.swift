import SwiftUI

struct SettingsSheet: View {
    enum Page: Identifiable {
        case settings, hosts

        var id: Self { self }
    }

    let page: Page
    @Environment(\.dismiss) private var dismiss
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
                InlineToolCallsToggle()
                TaskRowHostLabelPicker()
                DiffLayoutPicker()
            }
            Section {
                NavigationLink {
                    Form { DictationSettingsSection(showsHeader: false) }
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
