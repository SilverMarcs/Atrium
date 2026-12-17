import SwiftUI

struct T3SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    @State private var saving = false
    @State private var error: String?

    var body: some View {
        let backend = app.t3
        Form {
            Section("Local server") {
                LabeledContent(backend.version.map { "T3 Code " + $0 } ?? backend.failure ?? backend.status) {
                    if backend.failure != nil {
                        Button("Try Again") { backend.connect() }
                    } else {
                        Button("Open T3 Settings…") { openWindow(id: "t3-settings") }
                            .disabled(backend.version == nil)
                    }
                }
            }

            Section("Providers") {
                ForEach(app.localHost?.tasks?.providers ?? []) { instance in
                    LabeledContent {
                        if instance.isAvailable {
                            let count = instance.models?.count ?? 0
                            Text(count == 1 ? "1 model" : "\(count) models")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(instance.error ?? "Unavailable")
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    } label: {
                        Label {
                            Text(instance.provider.name)
                            if instance.provider.id != instance.provider.driver {
                                Text(instance.provider.id)
                            }
                        } icon: {
                            ProviderIcon(provider: instance.provider, isLive: instance.isAvailable)
                        }
                    }
                }
            }

            if let current = app.localHost?.tasks?.defaultPermissionMode {
                Section {
                    Picker("Permissions for new chats", selection: Binding(
                        get: { current },
                        set: { mode in
                            saving = true
                            error = nil
                            Task {
                                defer { saving = false }
                                if case .failed(let message) = await backend.send(["defaultPermission": mode.rawValue]) {
                                    error = message
                                }
                            }
                        }
                    )) {
                        ForEach(PermissionMode.allCases, id: \.self) { mode in
                            Label(mode.title, systemImage: mode.symbolName).tag(mode)
                        }
                    }
                    .disabled(saving || backend.version == nil)
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("Projects with their own T3 permission setting keep that override.")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("T3 Code")
    }
}
