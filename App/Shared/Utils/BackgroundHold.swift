import Foundation
#if os(iOS)
import UIKit
#endif

/// Keeps the iOS app running for a while after it leaves the screen, so work
/// already under way, such as a prompt on its way to the host, can finish.
/// Does nothing on the Mac.
@MainActor
final class BackgroundHold {
    #if os(iOS)
    private var task = UIBackgroundTaskIdentifier.invalid
    #endif

    init(_ name: String) {
        #if os(iOS)
        // Held strongly, so time running out always ends the task.
        task = UIApplication.shared.beginBackgroundTask(withName: name) {
            MainActor.assumeIsolated { self.end() }
        }
        #endif
    }

    func end() {
        #if os(iOS)
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
        #endif
    }
}
