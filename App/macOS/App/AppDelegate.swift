import AppKit
import UserNotifications

/// Launch, quit, and this Mac's alerts: the host decides when to alert, and
/// this shows the alerts and opens what they're about when clicked.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, MacAlerts {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        Self.raiseOpenFileLimit()
        NotificationRouting.shared.mac = self
    }

    /// Lifts launchd's default of 256 open files: the host's connections,
    /// file watchers and Git processes' pipes together can need more.
    private static func raiseOpenFileLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let target = min(limit.rlim_max, rlim_t(OPEN_MAX))
        guard limit.rlim_cur < target else { return }
        limit.rlim_cur = target
        setrlimit(RLIMIT_NOFILE, &limit)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        NotificationRouting.shared.onCameToFront()
    }

    // Show notifications even when the app is in the foreground
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // Opens the task that raised the notification, on this Mac's own host.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let app = AppModel.shared, let localHost = app.localHost,
           let threadID = userInfo["threadID"] as? String {
            app.selection = TaskRef(hostID: localHost.id, taskID: threadID)
        }
        clearBadge()
        completionHandler()
    }

    // MARK: - MacAlerts

    func alert(taskID: String, title: String, projectName: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = projectName
        content.subtitle = title
        content.body = body
        content.sound = .default
        content.userInfo = ["threadID": taskID]
        let request = UNNotificationRequest(identifier: "thread:\(taskID)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
        bounceDockIcon()
        if !NSApplication.shared.isActive { showBadge() }
    }

    func clearAlerts() {
        DeliveredNotifications.clearAll()
        clearBadge()
    }

    private func bounceDockIcon() {
        NSApplication.shared.requestUserAttention(.criticalRequest)
    }

    private func showBadge() {
        NSApplication.shared.dockTile.badgeLabel = " "
    }

    private func clearBadge() {
        NSApplication.shared.dockTile.badgeLabel = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        #if !DEBUG
        let alert = NSAlert()
        alert.messageText = "Quit Diffs?"
        alert.informativeText = "Are you sure you want to quit?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        #endif
        guard let backend = AppModel.shared?.t3 else { return .terminateNow }
        Task {
            await backend.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
