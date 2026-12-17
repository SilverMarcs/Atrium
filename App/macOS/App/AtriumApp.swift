import SwiftUI

@main
struct AtriumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var app = AppModel()
    @State private var updater = UpdaterManager()

    var body: some Scene {
        Window("Diffs", id: "atrium") {
            ContentView()
                .environment(app)
                .environment(app.hosts)
                .frame(minWidth: 600, minHeight: 400)
        }
        .defaultSize(width: 900, height: 600)
        .defaultLaunchBehavior(.presented)
        .commands {
            AppCommands(app: app, updater: updater)
        }

        Window("About Diffs", id: "about") {
            AboutView()
                .containerBackground(.regularMaterial, for: .window)
                .toolbar(removing: .title)
                .toolbarBackground(.hidden, for: .windowToolbar)
                .windowMinimizeBehavior(.disabled)
        }
        .windowBackgroundDragBehavior(.enabled)
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        Window("T3 Code", id: "t3") {
            T3WorkspaceView(backend: app.t3).frame(minWidth: 640, minHeight: 460)
        }
        .defaultSize(width: 1160, height: 760)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window("T3 Settings", id: "t3-settings") {
            T3WorkspaceView(backend: app.t3, settingsPage: "/settings/general")
                .frame(minWidth: 640, minHeight: 460)
        }
        .defaultSize(width: 940, height: 660)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        // The Settings scene centers pane actions in a separate preferences
        // toolbar. A regular window puts them beside the selected pane title.
        Window("Settings", id: "settings") {
            SettingsView()
                .environment(updater)
                .environment(app)
        }
        .defaultSize(width: 760, height: 580)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified)
        .commandsRemoved()
    }
}
