import SwiftUI

struct SettingsSheet: View {
    enum Page: Identifiable {
        case settings, hosts

        var id: Self { self }
    }

    let page: Page
    @Environment(\.dismiss) private var dismiss
    @Environment(HostDirectory.self) private var hosts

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

    private func dictationStatus(_ host: HostClient) -> String {
        guard host.isConnected else { return "Offline" }
        switch host.hello?.dictation {
        case .ready: return "Installed"
        case .downloading: return "Downloading…"
        case .removing: return "Removing…"
        case .notInstalled: return "Not installed"
        case nil: return "Unavailable"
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
                    Form {
                        Section {
                            ForEach(hosts.hosts, id: \.id) { host in
                                LabeledContent(host.name, value: dictationStatus(host))
                            }
                        } footer: {
                            if hosts.hosts.contains(where: { $0.isConnected && $0.hello?.dictation == .notInstalled }) {
                                Text("Download TinyASR in Dictation settings on your Mac.")
                            } else {
                                Text("Dictation runs on the Mac hosting each chat.")
                            }
                        }
                    }
                    .contentMargins(.top, 10)
                    .navigationTitle("Dictation")
                } label: {
                    LabeledContent {
                        Text(hosts.hosts.contains(where: \.canDictate) ? "On" : "Off")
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
