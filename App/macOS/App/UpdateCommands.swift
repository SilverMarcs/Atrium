import SwiftUI

/// Sparkle's "Check for Updates…", right after About in the app menu.
struct UpdateCommands: Commands {
    let updater: UpdaterManager

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheckForUpdates)
        }
    }
}
