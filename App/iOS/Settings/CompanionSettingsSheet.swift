import SwiftUI
import UserNotifications

struct CompanionSettingsSheet: View {
    @Environment(HostDirectory.self) private var hosts
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Task List") {
                    TaskRowHostLabelPicker()
                }
                Section {
                    DiffLayoutPicker()
                }
                NotificationSettingsSection()
                Section("Transcription") {
                    ForEach(hosts.hosts) { host in
                        TranscriptionPicker(host: host, title: hosts.hosts.count == 1 ? "Transcribe with" : host.name)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}

private struct TranscriptionPicker: View {
    let host: HostClient
    let title: String
    @State private var options: [VoiceOption] = []
    @State private var status: String?
    @State private var selection: VoiceDestination?

    var body: some View {
        VStack(alignment: .leading) {
            Picker(title, selection: $selection) {
                if let selection, !options.contains(where: { $0.destination == selection }) {
                    Text("Unavailable").tag(selection)
                } else if selection == nil {
                    Text("Choose…").tag(VoiceDestination?.none)
                }
                ForEach(options, id: \.destination) { option in
                    Text(option.label).tag(option.destination)
                }
            }
            .pickerStyle(.menu)
            .disabled(options.isEmpty)
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: selection) { _, value in
            if let value, value != host.voiceDestination { host.voiceDestination = value }
        }
        .task(id: host.isConnected) {
            selection = host.voiceDestination
            options = AppleSpeechEngine.isAvailable
                ? [VoiceOption(label: "Apple Speech", destination: .init(kind: .device))] : []
            guard host.isConnected else {
                status = "Host offline."
                return
            }
            status = "Loading…"
            do {
                let choices = try await host.voiceOptions()
                try Task.checkCancellation()
                options += choices
                status = options.isEmpty ? "Set up transcription in T3 Voice settings." : nil
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}

private struct NotificationSettingsSection: View {
    @Environment(HostDirectory.self) private var hosts
    @Environment(\.scenePhase) private var phase
    @State private var permission: UNAuthorizationStatus?
    @State private var pairing = false
    private let push = PushSubscriptions.shared

    var body: some View {
        Section {
            LabeledContent("Permission", value: permissionDescription)
            if permission == .denied {
                Button("Open Notification Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            } else if permission != nil {
                Button(permission == .notDetermined ? "Enable Notifications" : "Retry Registration") {
                    Task {
                        await push.register()
                        await refresh()
                    }
                }
            }
            if let error = push.registrationError {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(hosts.remoteHosts) { host in
                LabeledContent(host.name, value: push.status(for: host))
            }
            Button("Pair Again", systemImage: "qrcode.viewfinder") { pairing = true }
        } header: {
            Text("Notifications")
        } footer: {
            Text("If either device says to pair again, scan a new code from Diffs on your Mac under Settings → Remote → Pair Device. No need to forget the Mac first.")
        }
        .navigationDestination(isPresented: $pairing) { PairingScreen(repairingNotifications: true) }
        .onChange(of: hosts.pairingCount) { pairing = false }
        .task(id: phase) {
            guard phase == .active else { return }
            let previous = permission
            await refresh()
            if previous == .denied && permission == .authorized { await push.register() }
        }
    }

    private func refresh() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private var permissionDescription: String {
        switch permission {
        case .authorized: "Allowed"
        case .denied: "Off"
        case .notDetermined: "Not requested"
        case .provisional: "Quiet delivery"
        case .ephemeral: "Temporary"
        default: "Checking…"
        }
    }
}
