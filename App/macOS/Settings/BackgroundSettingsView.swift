import SwiftUI

/// The background host: how it's doing, how to restart or stop it, and its
/// item in the menu bar.
struct BackgroundSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var settings = app.integrationSettings
        let launcher = app.mac.launcher
        Form {
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.fill").foregroundStyle(color).imageScale(.small)
                        Text(title)
                        HostProblemButton(launcher: launcher).padding(.leading, 6)
                    }
                } label: {
                    Text("Status")
                    if let detail { Text(detail) }
                }
                if let status = app.mac.status {
                    LabeledContent("Version", value: status.version)
                }
            }
            .sectionActions {
                if launcher.problem == nil {
                    Menu("Restart") {
                        Button("Stop Everything and Quit…", role: .destructive, action: app.confirmStopEverything)
                    } primaryAction: {
                        app.restartHost()
                    }
                    .menuStyle(.button)
                    .fixedSize()
                }
            }

            Section {
                Toggle("Show in menu bar", isOn: $settings.isShownInMenuBar)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Background")
        .toolbar { ToolbarHeightPlaceholder() }
    }

    private var title: String {
        switch app.mac.launcher.problem {
        case .needsApproval: "Turned off"
        case .notInstalled: "Not installed"
        case .failed: "Can’t run"
        case nil: app.mac.status == nil ? "Starting…" : "Running"
        }
    }

    /// Only what's out of the ordinary.
    private var detail: String? {
        if let problem = app.mac.launcher.problem { return problem.advice }
        return app.mac.status?.isUpdatePending == true ? "Updates once nothing would be cut off" : nil
    }

    private var color: Color {
        app.mac.launcher.problem != nil ? .red : app.mac.status == nil ? .orange : .green
    }
}

/// Fills the window while the background host can't run and there's nothing else to show.
struct HostProblemView: View {
    let launcher: HostLauncher
    @Environment(AppModel.self) private var app

    var body: some View {
        if let problem = launcher.problem {
            ContentUnavailableView {
                Label(problem.title, systemImage: problem == .notInstalled ? "arrow.down.circle" : "exclamationmark.triangle")
            } description: {
                Text(problem.advice)
            } actions: {
                HostProblemButton(launcher: launcher)
                Button("Try the Demo") { app.hosts.startDemo() }
            }
        }
    }
}

/// Says why this Mac's own agents don't work, below whatever else the window
/// shows, or how to end a demo started because of it.
struct HostProblemBanner: View {
    let launcher: HostLauncher
    @Environment(AppModel.self) private var app

    var body: some View {
        if let problem = launcher.problem, let demo = app.hosts.demo {
            HStack {
                Text("These are sample chats. \(problem.advice)")
                Spacer(minLength: 0)
                Button("End Demo") { app.hosts.forget(demo) }
            }
            .padding(12)
            .background(.regularMaterial)
        } else if let problem = launcher.problem {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.title).font(.headline)
                    Text(problem.advice)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HostProblemButton(launcher: launcher)
            }
            .padding(12)
            .background(.regularMaterial)
        }
    }
}

/// What the user can do about a host that can't run, if anything.
private struct HostProblemButton: View {
    let launcher: HostLauncher

    var body: some View {
        switch launcher.problem {
        case .needsApproval: Button("Open System Settings", action: launcher.openSystemSettings)
        case .notInstalled: Link("Download", destination: HostLauncher.downloadURL).buttonStyle(.bordered)
        case .failed, nil: EmptyView()
        }
    }
}
