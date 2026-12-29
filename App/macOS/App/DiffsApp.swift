import SwiftUI

@main
struct DiffsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var app = AppModel()
    @State private var updater = UpdaterManager(delegate: AppUpdateDelegate())
    @State private var dictationSettings = DictationSettings()

    var body: some Scene {
        Window("Diffs", id: "diffs") {
            ContentView()
                .environment(app)
                .environment(app.hosts)
                .environment(dictationSettings)
                .environment(updater)
                .frame(minWidth: 600, minHeight: 400)
        }
        .defaultSize(width: 900, height: 600)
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

        Settings {
            SettingsView(mac: app.mac)
                .environment(updater)
                .environment(app)
                .environment(dictationSettings)
        }
        .defaultSize(width: 760, height: 580)
    }
}
