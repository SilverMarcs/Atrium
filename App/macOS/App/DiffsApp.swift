import SwiftDictation
import SwiftUI

@main
struct DiffsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var app = AppModel()
    #if !APP_STORE
    @State private var updater = UpdaterManager(delegate: AppUpdateDelegate())
    #endif
    @State private var dictationSettings = DictationSettings.diffs()

    var body: some Scene {
        Window("Diffs", id: "diffs") {
            ContentView()
                .environment(app)
                .environment(app.hosts)
                .environment(dictationSettings)
                #if !APP_STORE
                .environment(updater)
                #endif
                .frame(minWidth: 600, minHeight: 400)
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            AppCommands(app: app)
            #if !APP_STORE
            UpdateCommands(updater: updater)
            #endif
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
                #if !APP_STORE
                .environment(updater)
                #endif
                .environment(app)
                .environment(dictationSettings)
        }
        .defaultSize(width: 760, height: 580)
    }
}
