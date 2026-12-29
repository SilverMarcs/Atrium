import SwiftUI

/// This Mac as a host other devices connect to, and every host this Mac shows,
/// itself included. Every connected host's tasks show in the window at once.
struct RemoteSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var showingPairHost = false

    var body: some View {
        Form {
            if let host = app.localHost {
                RemoteAccessSections(access: host.remoteAccess, icon: host.icon) { host.send($0) }
                    .task { await host.follow(.remoteAccess) }
            }
            HostsSection(hosts: app.hosts)
        }
        .formStyle(.grouped)
        .navigationTitle("Remote")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingPairHost = true
                } label: {
                    Label("Pair Host…", systemImage: "plus")
                }
                .help("Pair with another Mac running Diffs")

                if let url = URL(string: "https://apps.apple.com/app/id6765783787") {
                    Button {
                        openURL(url)
                    } label: {
                        Label("Get iOS App", systemImage: "iphone")
                    }
                    .help("Get the Diffs iOS Companion App")
                }
            }
        }
        .sheet(isPresented: $showingPairHost) {
            PairHostSheet(hosts: app.hosts)
        }
    }
}

/// Other Macs this Mac connects to as a client.
private struct HostsSection: View {
    let hosts: HostDirectory

    var body: some View {
        Section {
            if hosts.remoteHosts.isEmpty {
                Text("No other hosts paired")
                    .foregroundStyle(.secondary)
            }
            ForEach(hosts.remoteHosts) { host in
                LabeledContent {
                    Button("Remove", role: .destructive) { hosts.forget(host) }
                } label: {
                    HostLabel(host: host)
                }
            }
        } header: {
            Text("Other Hosts")
        } footer: {
            Text("Use + in the toolbar to paste a pairing link from another Mac’s Diffs Settings.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Modal sheet to paste a pairing link from another Mac's Diffs Settings.
private struct PairHostSheet: View {
    let hosts: HostDirectory
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair a Host")
                .font(.headline)

            Text("Copy the pairing link from Settings → Remote on another Mac running Diffs and paste it below.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Pairing link", text: $link, prompt: Text("diffs://pair?…"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(pair)

            if let error = hosts.pairingError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if hosts.pairing != nil {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Pair", action: pair)
                    .buttonStyle(.borderedProminent)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hosts.pairing != nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: hosts.pairingCount) { dismiss() }
    }

    private func pair() {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parsed = PairingLink(url: url) else {
            hosts.pairingFailed(message: "That isn’t a Diffs pairing link.")
            return
        }
        hosts.pair(with: parsed)
    }
}
