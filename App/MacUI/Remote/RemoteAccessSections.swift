import SwiftUI

/// This Mac as a host: its advertised name and icon, remote access, pairing,
/// and the devices paired with it.
struct RemoteAccessSections: View {
    /// Nil until the host has said.
    let access: WireRemoteAccess?
    let icon: HostIcon
    let send: (HostRequest) -> Void
    @State private var hostName = ""
    @FocusState private var isEditingHostName: Bool

    var body: some View {
        Section {
            TextField("Name", text: $hostName, prompt: Text(access?.defaultHostName ?? ""))
                .focused($isEditingHostName)
                .disabled(access == nil)
                .onSubmit { commitHostName(normalizingField: true) }
                .onChange(of: isEditingHostName) {
                    if !isEditingHostName { commitHostName(normalizingField: true) }
                }
                .onChange(of: access?.customHostName, initial: true) {
                    if !isEditingHostName { hostName = access?.customHostName ?? "" }
                }
                .task(id: hostName) {
                    guard isEditingHostName else { return }
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    commitHostName(normalizingField: false)
                }
                .onDisappear { commitHostName(normalizingField: false) }
            Picker("Icon", selection: Binding(
                get: { icon },
                set: { send(.setHostIcon($0)) }
            )) {
                ForEach(HostIcon.allCases) { icon in
                    Image(systemName: icon.symbolName)
                        .help(icon.title)
                        .accessibilityLabel(icon.title)
                        .tag(icon)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Allow remote access", isOn: Binding(
                get: { access?.isEnabled ?? false },
                set: { send(.setRemoteAccess($0)) }
            ))
            .disabled(access == nil)
            if let access, access.isEnabled {
                LabeledContent("Status") {
                    RemoteAccessStatus(status: access.status)
                }
            }
        } header: {
            Text("This Mac")
        } footer: {
            Text("Your iPhone and other Macs running Diffs connect to this Mac with end-to-end encryption and show its name and icon.")
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sectionActions {
            if let url = URL(string: "https://apps.apple.com/app/id6765783787") {
                Link("Get the iOS App", destination: url)
            }
        }

        if let access, let url = access.pairingLink {
            Section {
                HStack {
                    Spacer()
                    PairingQRCodeView(url: url)
                        .frame(width: 160, height: 160)
                        .padding(8)
                        .background(.white, in: .rect(cornerRadius: 8))
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                HStack {
                    Button("Copy Pairing Link", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                    Spacer()
                    ShareLink("Share", item: url)
                }
            } header: {
                Text("Pair a Device")
            } footer: {
                Text("Scan this with your iPhone’s Camera, or paste the link into Diffs on another Mac. Each link works once.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Paired Devices") {
                if access.devices.isEmpty {
                    Text("No paired devices")
                        .foregroundStyle(.secondary)
                }
                ForEach(access.devices) { device in
                    PairedDeviceRow(device: device) {
                        send(.forgetDevice(device.id))
                    }
                }
            }
        }
    }

    private func commitHostName(normalizingField: Bool) {
        guard let access else { return }
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizingField { hostName = trimmed }
        guard trimmed != (access.customHostName ?? "") else { return }
        send(.setHostName(trimmed))
    }
}

private struct RemoteAccessStatus: View {
    let status: WireRemoteAccess.Status

    var body: some View {
        switch status {
        case .off:
            Text("Off")
                .foregroundStyle(.secondary)
        case .starting:
            Text("Starting…")
                .foregroundStyle(.secondary)
        case .connected:
            Label("Connected", systemImage: "circle.fill")
                .foregroundStyle(.secondary)
                .labelStyle(StatusLabelStyle(color: .green))
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }
}

private struct PairedDeviceRow: View {
    let device: WirePairedDevice
    let onRemove: () -> Void

    var body: some View {
        LabeledContent {
            Button("Remove", role: .destructive, action: onRemove)
        } label: {
            Label {
                Text(device.name)
                if device.isConnected {
                    Text("Connected")
                } else if let lastConnectedAt = device.lastConnectedAt {
                    Text("Last connected \(lastConnectedAt, format: .relative(presentation: .named))")
                }
            } icon: {
                Image(systemName: "laptopcomputer.and.iphone")
            }
        }
    }
}
