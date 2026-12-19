import SwiftUI

/// This Mac as a host other devices connect to, and every host this Mac shows,
/// itself included. Every connected host's tasks show in the window at once.
struct RemoteSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            ThisMacSections(server: app.server)
            HostsSection(hosts: app.hosts)
        }
        .formStyle(.grouped)
    }
}

private struct ThisMacSections: View {
    let server: HostServer
    private var connect: T3Connect { server.connect }

    var body: some View {
        Section {
            Toggle("Allow remote access", isOn: Binding(
                get: { connect.enabled }, set: { connect.setRemote($0) }
            ))
            .disabled(connect.busy || server.t3.server == nil)
            LabeledContent("Status") {
                if connect.busy { ProgressView().controlSize(.small) }
                Text(connect.status)
            }
            if connect.busy && !connect.enabled {
                HStack {
                    if let url = connect.signIn { Link("Sign in to T3 Connect", destination: url) }
                    Spacer()
                    Button("Cancel") { connect.cancel() }
                }
            }
            if let error = connect.error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("T3 Connect")
        } footer: {
            Text("T3 stays online while this Mac is awake. Keep Diffs open for push notifications.")
        }

        if connect.endpoint != nil {
            Section {
                if let url = connect.pairingURL {
                    HStack {
                        Spacer()
                        PairingQRCodeView(url: url)
                            .frame(width: 188, height: 188)
                            .padding(8)
                            .background(.white, in: .rect(cornerRadius: 8))
                        Spacer()
                    }
                    HStack {
                        Button("Copy Pairing Link", systemImage: "doc.on.doc") { Pasteboard.copy(url.absoluteString) }
                        Spacer()
                        ShareLink("Share", item: url)
                    }
                } else {
                    Button("Pair Device", systemImage: "qrcode") {
                        connect.pair(name: server.hostName, icon: server.hostIcon)
                    }
                }
            } header: {
                Text("Pair a Device")
            } footer: {
                if connect.pairingURL != nil {
                    Text("Single-use link. Expires in 5 minutes.")
                    if PushHost.shared.publicKey == nil {
                        Text("Push notifications are unavailable because Diffs couldn’t access the Mac’s Keychain.")
                    }
                }
            }
        }
        if connect.enabled {
            Section("Paired Devices") {
                if connect.devices.isEmpty { Text("No paired devices").foregroundStyle(.secondary) }
                ForEach(connect.devices) { device in
                    LabeledContent {
                        Button("Revoke", role: .destructive) { connect.revoke(device) }
                    } label: {
                        Text(device.name)
                        Text(connect.connectionStatus(device))
                        if device.client?.deviceType == "mobile", PushHost.deviceKey(device.label) == nil {
                            Text("Pair again with this Mac to enable push notifications.")
                        }
                    }
                }
            }
            .task {
                while !Task.isCancelled {
                    await connect.refresh()
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                }
            }
        }
    }
}

/// Other Macs this Mac connects to as a client.
private struct HostsSection: View {
    let hosts: HostDirectory
    @State private var showingPairHost = false

    var body: some View {
        Section("Other Hosts") {
            ForEach(hosts.remoteHosts) { host in
                LabeledContent {
                    Button("Remove", role: .destructive) { hosts.forget(host) }
                } label: {
                    HostLabel(host: host)
                }
            }
            Button("Connect to Another Mac…", systemImage: "plus") {
                showingPairHost = true
            }
            .sheet(isPresented: $showingPairHost) {
                PairHostSheet(hosts: hosts)
            }
        }
    }
}

/// Modal sheet to paste a pairing link from another Mac’s Diffs settings.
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

            TextField("Pairing link", text: $link, prompt: Text("https://….t3coderelay.com/pair#token=…"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(pair)

            if let error = hosts.pairingError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if hosts.isPairing {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Pair", action: pair)
                    .buttonStyle(.borderedProminent)
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hosts.isPairing)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: hosts.pairingCount) { dismiss() }
    }

    private func pair() {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parsed = PairingLink(url: url) else {
            hosts.pairingFailed(message: "Use a T3 Connect pairing link from the host Mac.")
            return
        }
        hosts.pair(with: parsed)
    }
}
