import SwiftUI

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

extension HostClient {
    private var voiceKey: String { "voice.destination." + id }

    var voiceDestination: VoiceDestination? {
        get {
            if let data = UserDefaults.standard.data(forKey: voiceKey) {
                return try? JSONDecoder().decode(VoiceDestination.self, from: data)
            }
            return AppleSpeechEngine.isAvailable ? VoiceDestination(kind: .device) : nil
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: voiceKey)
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
                guard case .voiceOptions(let choices) = try await host.request(.voiceOptions)
                else { throw HostClientError.unexpectedReply }
                try Task.checkCancellation()
                options += choices
                status = options.isEmpty ? "Set up transcription in T3 Voice settings." : nil
            } catch {
                if !Task.isCancelled { status = error.localizedDescription }
            }
        }
    }
}
