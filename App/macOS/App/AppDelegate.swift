import AppKit
import UserNotifications

/// Launch, quit, and clicks on this Mac's alerts. The background host shows
/// the alerts, and goes on once the app quits.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Quits without asking, as once the user was asked already.
    static var quitsAtOnce = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        AppModel.shared?.mac.setInFront(true)
    }

    func applicationDidResignActive(_ notification: Notification) {
        AppModel.shared?.mac.setInFront(false)
    }

    // Show notifications even when the app is in the foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// The app and the host share their notifications, so a click can reach either.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let target = AlertTarget(userInfo: response.notification.request.content.userInfo) { AppModel.shared?.open(target) }
        NSApp.dockTile.badgeLabel = nil
        completionHandler()
    }

    // MARK: - Quitting

    private static let skipsQuitQuestionKey = "quit.skipsQuestion"

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if DEBUG
        return .terminateNow
        #else
        if Self.quitsAtOnce || Self.isSessionEnding || UserDefaults.standard.bool(forKey: Self.skipsQuitQuestionKey) { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Diffs?"
        alert.informativeText = "Agents and commands keep running in the background."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Stop Everything and Quit")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Always keep running and don’t ask again"
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: Self.skipsQuitQuestionKey) }
            return .terminateNow
        case .alertSecondButtonReturn:
            Task {
                await AppModel.shared?.stopEverything()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        default:
            return .terminateCancel
        }
        #endif
    }

    /// Logging out, restarting or shutting down: a question would hold it up.
    private static var isSessionEnding: Bool {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        return reason.map { [kAELogOut, kAEReallyLogOut, kAERestart, kAEShowRestartDialog, kAEShutDown, kAEShowShutdownDialog]
            .contains($0.enumCodeValue) } ?? false
    }
}
